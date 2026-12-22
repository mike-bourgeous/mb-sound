module MB
  module Sound
    module GraphNode
      # Mastering presets and the loudness rider as graph methods
      # (mastering-1; see Mastering).  Included in GraphNode and Channels;
      # bundles go through whole (one chain for every channel).
      module MasteringMethods
        # Masters this signal with +preset+ (:club, :streaming, :quiet, :vinyl).
        # It is usually the whole mix (a stereo bundle); +preset+ may also be a
        # Mastering::Preset, and +options+ go to Mastering.from_preset (+lufs:+,
        # +platform:+, +ceiling:+, +drive:+, +ride:+, +mono:+, +glue:+, +clip:+,
        # +de_ess:+).  Also available as #mastering.
        #
        # The chain's trim (its gain stage) is the preset's +drive+, or the
        # gain a render measured to reach the target (see
        # PlaybackMethods#render), or a rider (+ride: true+).
        #
        #     master { |mix| mix.reverb(:hall, wet: -12.db).master(:club) }
        #     play file_input('mix.flac').master(:streaming, platform: :apple)
        def master(preset = :club, **options)
          # (a section of its own, so its stages' numbers aren't knobs of the
          # sound: a preset's chain is one thing)
          EffectSection.new(Mastering, :master, self).built(Mastering.build(Mastering.from_preset(preset, **options), self))
        end
        alias mastering master

        # Rides this signal's level toward +target+ LUFS with a slow gain
        # (Rider).  +target+ is LUFS or a Loudness::TARGETS name; the gain
        # follows the short-term loudness (see Rider: +start+, +range+, +down+,
        # +up+, +gate+).  Put a limiter after it.
        #
        #     master { |mix| mix.ride(-14).limit(ceiling: -1.db) }
        def ride(target, start: 0.db, range: 9.db, down: 3.0, up: 10.0, gate: 10.0)
          cells = EffectSection.new(DynamicsSettings::Ride, :ride, self)
          cells.unplaced(:target) unless target.is_a?(Numeric)
          target = Mastering.target_of(target).lufs unless target.is_a?(Numeric)
          rider = Rider.new(outputs, target: target, start: start, range: range, down: down, up: up, gate: gate)
          cells.hand(:target, target) { |v| rider.target = v }
          cells.hand(:range, cells.signed(:range, range, 1)) { |v| rider.range = v }
          { down: down, up: up, gate: gate }.each { |n, v0| cells.hand_time(n, v0) { |v| rider.time(n, v) } }
          cells.built(rider)
        end
      end
    end
  end
end

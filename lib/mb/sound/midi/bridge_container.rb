module MB
  module Sound
    module MIDI
      module Bridge
        # Where the bridge's hub runs in a container (bin/midi/midi_bridge.rb
        # --container): a checkout on the container's own disk when it has
        # one (HUB_CHECKOUT: it starts at once and uses its own builds; the
        # coordinator made one by hand on 2026-12-13 after the hub died on
        # /app's stale extension), else /app, saying that it starts slowly
        # over the shared tree and uses /app's builds.  `midi_bridge.rb
        # --hub-checkout` makes or refreshes it, never compiling in /app.
        module Container
          # The container-local checkout the hub runs from when it exists.
          HUB_CHECKOUT = '/claude/worktrees/bridge-hub'

          module_function

          # The checkout inside +container+ (run with +engine+: podman or
          # docker) the hub runs from: +workdir+, else HUB_CHECKOUT when the
          # container has it, else /app.  Says which on +out+.  +runner+
          # runs a command and returns true when it succeeded (through
          # MB::Sound::Starter, as every process start in lib/).
          def workdir(engine, container, workdir, out: $stderr, runner: ->(*cmd) { Starter.capture(*cmd, err: :null, timeout: 30)[2]&.success? })
            return workdir if workdir

            if runner.(engine, 'exec', container, 'test', '-x', File.join(HUB_CHECKOUT, 'bin/midi/midi_bridge.rb'))
              out.puts "midi_bridge.rb: the hub runs from #{HUB_CHECKOUT} in #{container} (its own checkout and builds)"
              HUB_CHECKOUT
            else
              out.puts "midi_bridge.rb: the hub runs from /app in #{container}: it starts slowly over the shared tree and uses /app's builds " \
                       '(bin/midi/midi_bridge.rb --hub-checkout in the container makes a local one)'
              '/app'
            end
          end

          # The commands that make or refresh checkout +path+ at master-ai:
          # a detached, locked worktree of +repo+'s repository (sharing its
          # refs), then its gems and a compile there.  Raises for /app.
          def checkout_steps(path, repo:)
            if File.expand_path(path) == '/app'
              raise ArgumentError, "--hub-checkout: /app is the shared checkout: the hub's must be another (compiling in /app is the maintainer's own)"
            end

            first = if File.exist?(File.join(path, '.git'))
                      ['git', '-C', path, 'checkout', '--quiet', '--detach', 'master-ai']
                    else
                      ['git', '-C', repo, 'worktree', 'add', '--lock', '--reason', 'bridge hub checkout', '--detach', path, 'master-ai']
                    end
            [first, ['bundle', 'install', '--quiet'], ['bundle', 'exec', 'rake', '-f', 'Rakefile', 'compile']]
          end

          # Runs #checkout_steps (each in +path+ once it exists), saying each
          # on +out+.  Returns 0, or the failing step's exit status.
          def checkout(path, repo:, out: $stdout, runner: nil)
            runner ||= lambda { |*cmd, chdir:|
              text, _, st = Starter.capture(*cmd, err: :out, chdir: chdir)
              out.print(text) unless st&.success?
              st&.success?
            }
            checkout_steps(path, repo: repo).each do |cmd|
              out.puts "midi_bridge.rb --hub-checkout: #{cmd.join(' ')}"
              return 1 unless runner.(*cmd, chdir: File.directory?(path) ? path : repo)
            end
            out.puts "midi_bridge.rb --hub-checkout: #{path} is at master-ai and compiled"
            0
          end
        end
      end
    end
  end
end

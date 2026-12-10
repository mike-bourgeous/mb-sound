require 'json'

module MB
  module Sound
    # What forces PipeWire's quantum (its period), read from PipeWire's own
    # tools for DeviceReport when PipeWire pulls more frames than mb-sound
    # asked for (pw-quantum-1, 2026-12-06: the maintainer's desktop pulled
    # 1024 frames because of a global clock.force-quantum and other
    # clients' node.force-quantum, which Ubuntu Studio's PIPEWIRE_QUANTUM
    # in /etc/profile.d gives every program started from the login
    # session).
    #
    # .forces runs `pw-dump` (every object: the settings metadata and each
    # node's properties), or `pw-metadata -n settings` where pw-dump fails
    # (the global settings alone), through MB::Sound::Starter (never a fork
    # of the console), with a short timeout; nil when neither tool answers.
    # Only DeviceReport calls it, and only when the period is wrong.  The
    # parsers are separate, so specs feed them captured outputs.  In the
    # console (live mode), a tool that doesn't answer in time says so as
    # it happens, so the wait isn't silent (fixes-24, the maintainer,
    # 2026-12-06: "Keep the fallback but if this happens in an
    # interactive context let the user know what's going on somehow").
    module PipeWire
      # Seconds each tool may take.
      TIMEOUT = 2

      # Settings keys .forces reports.
      SETTINGS = %w[clock.force-quantum clock.force-rate clock.quantum clock.min-quantum clock.max-quantum clock.rate].freeze

      # systemd user units known to set the global clock.force-quantum at
      # every PipeWire start, with who installs them (Ubuntu Studio's runs
      # `ubuntustudio-audio-config startup`, which sources its profile.d
      # file and runs `pw-metadata -n settings 0 clock.force-quantum <n>`;
      # read from ubuntustudio-installer 1.18.5, Ubuntu 24.04).
      FORCE_SERVICES = { 'ubuntustudio-pwconfig-start.service' => 'Ubuntu Studio' }.freeze

      # A node forcing a quantum: its name, the frames, its process id (nil
      # if PipeWire doesn't know), and its state ('running', 'idle',
      # 'suspended', ...; a node's force applies while it runs).
      Node = Struct.new(:name, :force, :pid, :state, keyword_init: true)

      class << self
        # What forces the quantum, as { settings: { key => Integer }, nodes:
        # [Node], source: 'pw-dump' or 'pw-metadata' }, or nil when neither
        # tool answers (not installed, no PipeWire running, a timeout).
        # Nodes of +exclude_pid+ (this process: its own request) are left
        # out.  +env+ is passed to the tools (specs: a private daemon).
        #
        # In live mode, a tool that timed out prints one line as it happens
        # (Internal.device_note): pw-dump's that pw-metadata is tried next,
        # and when that fails too after a wait, that the reasons printed
        # next may be incomplete.  Tools that fail at once (not installed,
        # no PipeWire) print nothing.
        def forces(exclude_pid: Process.pid, env: {}, timeout: TIMEOUT)
          out, dump_slow = try(env, timeout, 'pw-dump')
          if out && (f = parse_dump(out, exclude_pid: exclude_pid))
            return f
          end
          waiting("Audio out: reading PipeWire's state (pw-dump didn't answer in #{secs(timeout)} s; trying pw-metadata)…") if dump_slow

          out, meta_slow = try(env, timeout, 'pw-metadata', '-n', 'settings')
          s = out && parse_metadata(out)
          if s.nil? && (dump_slow || meta_slow)
            why = meta_slow ? "pw-metadata didn't answer in #{secs(timeout)} s#{' either' if dump_slow}" : 'pw-metadata failed too'
            waiting("Audio out: couldn't read PipeWire's state (#{why}); the reasons that follow may be incomplete")
          end
          s && { settings: s, nodes: [], source: 'pw-metadata' }
        end

        # Parses `pw-dump` output (a JSON Array of objects): the "settings"
        # Metadata's SETTINGS (subject 0) and every Node whose properties
        # have a positive node.force-quantum.  nil if it isn't pw-dump's
        # output.
        def parse_dump(text, exclude_pid: nil)
          objs = JSON.parse(text)
          return nil unless objs.is_a?(Array)

          settings = {}
          nodes = []
          # (a node's process id is on its client: node props name the
          # client.id, the Client's props its application.process.id;
          # PipeWire 1.4.2)
          pids = objs.each_with_object({}) { |o, h|
            next unless o.is_a?(Hash) && o['type'].to_s.end_with?(':Client')
            pid = number(o.dig('info', 'props', 'application.process.id'))
            h[o['id']] = pid if pid
          }
          objs.each do |o|
            next unless o.is_a?(Hash)

            case o['type'].to_s
            when /:Metadata\z/
              next unless o.dig('props', 'metadata.name') == 'settings'

              Array(o['metadata']).each do |m|
                next unless m.is_a?(Hash) && m['subject'].to_i == 0 && SETTINGS.include?(m['key'])
                v = number(m['value'])
                settings[m['key']] = v if v
              end
            when /:Node\z/
              props = o.dig('info', 'props')
              next unless props.is_a?(Hash)
              force = number(props['node.force-quantum'])
              next unless force&.positive?
              pid = number(props['application.process.id']) || pids[number(props['client.id'])]
              next if exclude_pid && pid == exclude_pid
              name = props['node.name'] || props['application.name'] || props['client.name'] || "node #{o['id']}"
              nodes << Node.new(name: name.to_s, force: force, pid: pid, state: o.dig('info', 'state')&.to_s)
            end
          end
          { settings: settings, nodes: nodes, source: 'pw-dump' }
        rescue JSON::ParserError
          nil
        end

        # Parses `pw-metadata -n settings` output ("update: id:0
        # key:'clock.force-quantum' value:'1024' type:''" lines) into {
        # key => Integer } for SETTINGS; nil without any update line.
        def parse_metadata(text)
          pairs = text.scan(/update: id:0 key:'([^']*)' value:'([^']*)'/)
          return nil if pairs.empty?
          pairs.each_with_object({}) { |(k, v), h|
            n = number(v)
            h[k] = n if n && SETTINGS.include?(k)
          }
        end

        # The first of FORCE_SERVICES that systemd says is enabled for the
        # user, as [unit, who], or nil (none, no systemctl, a timeout).
        def force_service(env: {}, timeout: TIMEOUT)
          FORCE_SERVICES.each do |unit, who|
            out = run(env, timeout, 'systemctl', '--user', 'is-enabled', unit)
            return [unit, who] if out&.strip == 'enabled'
          end
          nil
        end

        # The value of +name+ in process +pid+'s environment
        # (/proc/<pid>/environ, readable for the user's own processes), or
        # nil.
        def environ(pid, name)
          return nil unless pid && ProcessStats.linux?
          File.binread("/proc/#{Integer(pid)}/environ").split("\0").each do |kv|
            return kv.byteslice(name.bytesize + 1..).force_encoding(Encoding::UTF_8) if kv.start_with?("#{name}=")
          end
          nil
        rescue SystemCallError, ArgumentError, TypeError
          nil
        end

        private

        # Runs +cmd+ through the Starter; its stdout, or nil when it is
        # missing, fails, or times out.
        def run(env, timeout, *cmd)
          try(env, timeout, *cmd).first
        end

        # #run's stdout (or nil), and true when +cmd+ ran out of +timeout+
        # (the Starter killed it, or not even that answered).
        def try(env, timeout, *cmd)
          out, _, status = Starter.capture(env, *cmd, err: :null, timeout: timeout)
          return [out, false] if status&.success?
          [nil, status.nil? || (status.signaled? && status.termsig == Signal.list['KILL'])]
        rescue SystemCallError, Starter::Dead, IOError
          [nil, false]
        end

        # Says +text+ about a slow tool in live mode (the console), where a
        # silent wait of seconds looks like a hang; scripts and specs stay
        # quiet.
        def waiting(text)
          Internal.device_note(text) if MB::Sound.live?
        end

        def secs(s) = s == s.round ? s.round.to_s : s.to_s

        # An Integer from a number or a numeric String ("1024", 1024), else
        # nil.
        def number(v)
          case v
          when Integer then v
          when Float then v.to_i
          when String then v.strip.match?(/\A-?\d+\z/) ? v.to_i : nil
          end
        end
      end
    end
  end
end

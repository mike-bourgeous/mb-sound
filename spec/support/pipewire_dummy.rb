require 'tmpdir'
require 'fileutils'
require 'rbconfig'

# Starts a private PipeWire daemon (its stock configuration: a Dummy-Driver
# and no session manager or sound card) in a temporary runtime directory,
# so specs can run JACK clients through PipeWire's libjack (pipewire-jack)
# in child processes (live-low-1: the period request).  Nothing touches the
# user's PipeWire: the daemon's sockets are in its own XDG_RUNTIME_DIR.
#
#     before(:each) { @pw_error = PipeWireDummy.start; skip @pw_error if @pw_error }
#     after(:each) { PipeWireDummy.stop }
#
# (a daemon per example, about 0.1 s each: a shared one carries the last
# example's quantum and settings into the next)
#     PipeWireDummy.run_ruby(code)   # => [stdout, stderr, status]
module PipeWireDummy
  # Where pw-jack points ld.so for PipeWire's libjack (Debian's layout).
  JACK_DIRS = %w[/usr/lib/x86_64-linux-gnu/pipewire-0.3/jack /usr/lib64/pipewire-0.3/jack /usr/lib/pipewire-0.3/jack].freeze

  START_TIMEOUT = 10

  class << self
    attr_reader :dir

    # Starts the daemon; nil on success, else a reason to skip.
    # +context+ adds daemon settings (context.properties, e.g.
    # 'clock.power-of-two-quantum' => false) through a pipewire.conf.d
    # drop-in in the daemon's own XDG_CONFIG_HOME.
    def start(context: {})
      return 'pipewire is not installed' unless system('which pipewire > /dev/null 2>&1')
      @jack_dir = JACK_DIRS.find { |d| File.exist?(File.join(d, 'libjack.so.0')) }
      return "PipeWire's libjack (pipewire-jack) is not installed" unless @jack_dir

      # (a short path: unix socket names are at most 107 bytes)
      @dir = Dir.mktmpdir('mbpw', '/tmp')
      File.chmod(0o700, @dir)
      @log = File.join(@dir, 'pipewire.log')
      daemon_env = env
      unless context.empty?
        conf = File.join(@dir, 'config', 'pipewire', 'pipewire.conf.d')
        FileUtils.mkdir_p(conf)
        props = context.map { |k, v| "  #{k} = #{v}" }.join("\n")
        File.write(File.join(conf, 'spec.conf'), "context.properties = {\n#{props}\n}\n")
        daemon_env = env.merge('XDG_CONFIG_HOME' => File.join(@dir, 'config'))
      end
      @pid = spawn(daemon_env, 'pipewire', out: File::NULL, err: [@log, 'w'])
      deadline = MB::U.clock_now + START_TIMEOUT
      until File.socket?(File.join(@dir, 'pipewire-0')) && metadata('settings')
        _, status = Process.wait2(@pid, Process::WNOHANG)
        if status
          @pid = nil
          return "pipewire exited (#{status.exitstatus.inspect}): #{File.read(@log)[0, 300]}"
        end
        if MB::U.clock_now > deadline
          stop
          return "pipewire did not start within #{START_TIMEOUT} s"
        end
        sleep 0.05
      end
      nil
    end

    # Ends the daemon as a restart or a crash would for its clients,
    # keeping its runtime directory for #restart (reconnect-1).
    def kill(signal = 'TERM')
      raise 'PipeWireDummy has no daemon running' unless @pid

      Process.kill(signal, @pid)
      Process.wait(@pid)
      @pid = nil
      File.delete(File.join(@dir, 'pipewire-0')) if File.socket?(File.join(@dir, 'pipewire-0'))
      nil
    end

    # Starts the daemon again in the same runtime directory after #kill.
    # Returns nil, or the reason it did not start.
    def restart
      raise 'PipeWireDummy has no runtime directory (call #start first)' unless @dir
      raise 'PipeWireDummy is already running a daemon' if @pid

      @pid = spawn(env, 'pipewire', out: File::NULL, err: [@log, 'a'])
      deadline = MB::U.clock_now + START_TIMEOUT
      until File.socket?(File.join(@dir, 'pipewire-0')) && metadata('settings')
        return "pipewire did not restart within #{START_TIMEOUT} s" if MB::U.clock_now > deadline
        sleep 0.05
      end
      nil
    end

    # The environment for a JACK client of the daemon: #env plus PipeWire's
    # libjack (pw-jack's LD_LIBRARY_PATH).
    def jack_env
      env.merge('LD_LIBRARY_PATH' => [@jack_dir, ENV['LD_LIBRARY_PATH']].compact.join(':'))
    end

    def stop
      if @pid
        Process.kill('TERM', @pid) rescue nil
        Process.wait(@pid) rescue nil
        @pid = nil
      end
      FileUtils.rm_rf(@dir) if @dir
      @dir = nil
    end

    # The environment that points PipeWire clients at the daemon.
    def env
      { 'XDG_RUNTIME_DIR' => @dir, 'PIPEWIRE_RUNTIME_DIR' => @dir, 'PIPEWIRE_REMOTE' => nil }
    end

    # The daemon's metadata +name+ as { key => value }, or nil.
    def metadata(name)
      out = IO.popen(env, ['pw-metadata', '-n', name], err: File::NULL, &:read)
      return nil unless $?.success? && out.include?('update:')
      out.scan(/key:'([^']*)' value:'([^']*)'/).to_h
    rescue SystemCallError
      nil
    end

    # Sets the daemon's settings metadata +key+ to +value+ (pw-metadata;
    # clock.force-quantum 0 undoes a force).  True on success.
    def setting(key, value)
      system(env, 'pw-metadata', '-n', 'settings', '0', key.to_s, value.to_s, out: File::NULL, err: File::NULL)
    end

    # Starts Ruby +code+ like .run_ruby but in the background, for another
    # client that stays while an example runs: returns [pid, stdin, stdout]
    # (the code may wait for stdin's end; .finish closes it and waits).
    def start_ruby(code, extra = {})
      in_r, in_w = IO.pipe
      out_r, out_w = IO.pipe
      pid = spawn(child_env(extra), RbConfig.ruby, '-I', LIB, '-e', "require 'mb/sound'\n#{code}", in: in_r, out: out_w, err: File::NULL)
      [in_r, out_w].each(&:close)
      [pid, in_w, out_r]
    end

    # Ends a .start_ruby child: closes its stdin, waits up to +timeout+
    # seconds, then kills it.
    def finish(pid, stdin, stdout, timeout: 10)
      stdin.close unless stdin.closed?
      deadline = MB::U.clock_now + timeout
      sleep 0.02 until Process.wait(pid, Process::WNOHANG) || MB::U.clock_now > deadline
      if MB::U.clock_now > deadline
        Process.kill('KILL', pid) rescue nil
        Process.wait(pid) rescue nil
      end
    rescue Errno::ECHILD
      nil
    ensure
      stdout.close unless stdout.closed?
    end

    LIB = File.expand_path('../../lib', __dir__)

    def child_env(extra)
      env.merge('LD_LIBRARY_PATH' => [@jack_dir, ENV['LD_LIBRARY_PATH']].compact.join(':'), 'OUTPUT_TYPE' => nil, 'AUDIO_BACKEND' => nil).merge(extra)
    end

    # Runs Ruby +code+ in a child with mb-sound loaded and PipeWire's
    # libjack (pw-jack's LD_LIBRARY_PATH), plus +extra+ environment.
    # Returns [stdout, stderr, Process::Status].
    def run_ruby(code, extra = {}, timeout: 60)
      lib = LIB
      e = child_env(extra)
      out_r, out_w = IO.pipe
      err_r, err_w = IO.pipe
      pid = spawn(e, RbConfig.ruby, '-I', lib, '-e', "require 'mb/sound'\n#{code}", out: out_w, err: err_w)
      out_w.close
      err_w.close
      reader = Thread.new { out_r.read }
      err_reader = Thread.new { err_r.read }
      unless reader.join(timeout)
        Process.kill('KILL', pid) rescue nil
      end
      _, status = Process.wait2(pid)
      out = reader.value
      err = err_reader.value
      [out, err, status]
    ensure
      [out_r, err_r].each { |io| io&.close unless io&.closed? }
    end
  end

  at_exit { stop }
end

#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Bridges one MIDI device into another machine or a container, with firm
# rules on what may be sent to it: run where the device is plugged in
# (the host), with the other end (the hub) as its COMMAND.
#
# Usage:
#   midi_bridge.rb [--api alsa] [--allow FLAGS] PORT -- COMMAND ARGS...   the host, with COMMAND as the link
#   midi_bridge.rb [--api alsa] [--allow FLAGS] --container NAME PORT     the same, COMMAND being NAME's hub
#   midi_bridge.rb [--api alsa] [--allow FLAGS] PORT                      the host on its own stdin/stdout (socat, ssh)
#   midi_bridge.rb --hub [--save LINK.jsonl]                              the hub (what COMMAND runs)
#
# Into a container (podman or docker; dock.sh names its container
# mb-sound, which --container auto finds):
#
#   bin/midi/midi_bridge.rb --api alsa BCF2000 -- podman exec -i -w /mb-sound CONTAINER bin/midi/midi_bridge.rb --hub
#   bin/midi/midi_bridge.rb --api alsa --container auto BCF2000
#
# With --container, the hub runs from a checkout on the container's own
# disk when there is one (/claude/worktrees/bridge-hub: it
# starts at once and uses its own builds), else from /mb-sound (a note says it
# starts slowly over the shared tree and uses /mb-sound's builds); --workdir
# names another.  Inside the container, make or refresh it at master-ai
# (a detached worktree of /mb-sound's repository, compiled there; never a
# compile in /mb-sound):
#
#   bin/midi/midi_bridge.rb --hub-checkout
#
# The host opens only PORT's two ports (part of the device's name, as
# bin/midi's other scripts take it; no match lists the ports), stamps what
# the device sends, and passes it all to the hub; the hub offers the device
# to that machine's programs as an ordinary MIDI port named "bridge:NAME"
# (midi_events.rb BCF, sysex.rb send --to BCF, the console's midi_out,
# MIDI::Input and MIDI::Output), for as many of them at once as want it.
# Ctrl-C on the host ends both halves; programs using the device get a
# clear error.
#
# What the host sends to the device (MB::Sound::MIDI::Bridge::Policy; the
# rules are checked on the host, so nothing on the other side gets around
# them, and every refusal is printed here, answered to the sender, and
# counted at the end):
#   notes, controllers, pressure, bends               always
#   the universal identity request, a device's
#   read-only requests (B-Control: identity, data,
#   global setup, preset names, snapshot)              always
#   uploads into the working preset (BCL lines)        --allow upload
#   ... with $store, $recall, or a $global section     --allow upload,store / recall / global
#   selecting a preset, program changes                --allow select
#   system common and real-time messages               --allow system
#   other SysEx                                        --allow hex:F04310 (its first bytes)
#   firmware messages                                  never (no flag)
# Everything the device sends passes to the hub.

require 'bundler/setup'
require 'shellwords'

# (the COMMAND after "--" is the link's, not this script's options)
BRIDGE_COMMAND = (i = ARGV.index('--')) ? ARGV.slice!(i..)[1..] : nil

require 'mb-sound'

BRIDGE_PARAMS = {
  hub: [false, 'the local end: offer the bridged device here (the link is stdin and stdout; what COMMAND runs)'],
  api: [nil, String, 'host: the MIDI API for the device: alsa, jack, or core'],
  out: [nil, String, "host: part of the device's destination name, if it differs from PORT"],
  allow: [nil, String, 'host: more to allow (a comma list): upload, store, recall, global, select, system, hex:F0...'],
  container: [nil, String, "host: run the hub in this container (\"auto\": dock.sh's name)"],
  engine: [nil, String, 'host: podman or docker for --container (default: podman if installed)'],
  workdir: [nil, String, "host: the mb-sound checkout inside the container (--container; default: /claude/worktrees/bridge-hub when it's there, else /mb-sound)"],
  hub_checkout: [false, "in the container: make or refresh /claude/worktrees/bridge-hub (or --workdir) at master-ai and compile it there"],
  save: [nil, String, 'hub: also keep the link in this event log (.jsonl)'],
  status: [true, 'host: a table of counts by kind of message on a terminal (--no-status: none)'],
  color: [true, 'host: color the table (--no-color: plain; also NO_COLOR)'],
}.freeze

# The container's name for --container: NAME, or with "auto" the one
# dock.sh creates (its APPNAME).
def bridge_container(name)
  return name unless name == 'auto'

  dock = File.expand_path('../../dock.sh', __dir__)
  found = File.exist?(dock) && File.read(dock)[/^APPNAME=(\S+)/, 1]
  found || raise(ArgumentError, "--container auto: no dock.sh beside this script to read the container's name from; give the name")
end

# podman when installed, else docker.
def bridge_engine(engine)
  return engine if engine

  ENV['PATH'].to_s.split(File::PATH_SEPARATOR).any? { |d| File.executable?(File.join(d, 'podman')) } ? 'podman' : 'docker'
end

# The link's IOs on this process's own stdin and stdout; whatever else
# would print to stdout goes to stderr instead.
def bridge_stdio
  link_out = STDOUT.dup
  link_out.binmode
  STDOUT.reopen(STDERR)
  STDIN.binmode
  [STDIN, link_out]
end

def run_hub(p)
  link_in, link_out = bridge_stdio
  hub = MB::Sound::MIDI::Bridge::Hub.new(link_in: link_in, link_out: link_out, save: p.save)
  Signal.trap('TERM') { hub.stop('the hub was stopped (TERM)') }
  MB::Sound::CtrlC.quits { hub.run }
  0
end

def run_host(port, command, p)
  # (the rules first: a mistyped flag stops before anything opens)
  MB::Sound::MIDI::Bridge::Policy.new(p.allow.to_s)
  child = nil
  host = nil
  link_out = nil
  r = MB::Sound::CtrlC.quits do
    if command
      to_child_r, to_child_w = IO.pipe
      from_child_r, from_child_w = IO.pipe
      # (its own process group: Ctrl-C here reaches only this process,
      # which ends the link with a bye)
      child = MB::Sound::Starter.spawn(*command, in: to_child_r, out: from_child_w, pgroup: true)
      to_child_r.close
      from_child_w.close
      link_in = from_child_r
      link_out = to_child_w
    else
      link_in, link_out = bridge_stdio
    end

    host = MB::Sound::MIDI::Bridge::Host.new(port, link_in: link_in, link_out: link_out, api: p.api, allow: p.allow.to_s, out: p.out,
                                                   status: p.status && $stderr.tty?, color: p.color && MB::Sound::ColorPolicy.color?($stderr))
    rules = host.policy.allow
    $stderr.puts "midi bridge: allowing #{rules.empty? ? 'only the defaults (no uploads, stores, selects, or other SysEx)' : rules.join(', ')}; firmware never"
    $stderr.puts "midi bridge: #{host.input.connected_to} -> the hub#{" (#{command.shelljoin})" if command} (Ctrl-C stops)"
    host.run
  end
  host&.stop('the host stopped (Ctrl-C)') if r == :interrupted
  0
ensure
  if host
    host.close
    $stderr.puts
    host.summary.each { |l| $stderr.puts l }
  elsif link_out && !link_out.closed?
    link_out.close # (the hub hears the link end)
  end
  if child
    st = child.wait(3)
    unless st
      child.kill(:TERM)
      child.wait(2) || (child.kill(:KILL) && child.wait(2))
    end
  end
end

MB::Sound.script(args: 0..1, **BRIDGE_PARAMS) { |(port), p|
  status = begin
    if p.hub_checkout
      raise ArgumentError, '--hub-checkout takes no PORT' if port

      MB::Sound::MIDI::Bridge::Container.checkout(p.workdir || MB::Sound::MIDI::Bridge::Container::HUB_CHECKOUT, repo: File.expand_path('../..', __dir__))
    elsif p.hub
      raise ArgumentError, '--hub takes no PORT (the host names the device)' if port
      raise ArgumentError, "--hub runs as the host's command: nothing goes after --" if BRIDGE_COMMAND

      run_hub(p)
    else
      raise ArgumentError, 'give part of the device\'s MIDI port name (bin/midi/sysex.rb ports lists them)' if port.nil?

      command = BRIDGE_COMMAND
      if p.container
        raise ArgumentError, '--container or a COMMAND after --, not both' if command

        engine = bridge_engine(p.engine)
        name = bridge_container(p.container)
        command = [engine, 'exec', '-i', '-w', MB::Sound::MIDI::Bridge::Container.workdir(engine, name, p.workdir), name, 'bin/midi/midi_bridge.rb', '--hub']
      end
      raise ArgumentError, 'nothing after --: give the COMMAND that runs the hub' if command&.empty?

      run_host(port, command, p)
    end
  rescue MB::Sound::MIDI::Ports::NotFound, MB::Sound::MIDI::Ports::Ambiguous, MB::Sound::MIDI::Bridge::Error, ArgumentError, SystemCallError => e
    $stderr.puts "midi_bridge.rb: #{e.message}"
    1
  end
  exit status
}

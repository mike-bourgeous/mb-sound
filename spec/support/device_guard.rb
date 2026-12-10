# Specs never play to, or record from, a real sound card (ux-friction-12;
# the maintainer, 2026-12-10, running specs natively on macOS: "I think
# rspec played audio to my live audio device").  The container's Dockerfile
# sets OUTPUT_TYPE=null, so `MB::Sound.output`, `play`, and Sessions without
# an output were NullOutputs there and DeviceOutputs on his Mac.
#
# Two parts:
# - OUTPUT_TYPE defaults to null for the whole run (and the processes it
#   starts) when it is unset (INPUT_TYPE stays as it is: ScriptRunner reads
#   a set one as "an input is given", and no spec reached a capture device
#   without asking);
# - FastAudio::Playback and FastAudio::Capture, the sound card streams
#   under DeviceOutput and DeviceInput, raise DeviceGuard::Opened when
#   asked to try a backend that reaches a sound card (before opening), or
#   when they opened on one (closing the stream first): anything but
#   miniaudio's null device, or JACK while JACK_DEFAULT_SERVER names a
#   spec's dummy server (JackDummy).  PipeWire dummies run in child processes (PipeWireDummy),
#   outside this guard; their environment points at the dummy.
#
# MB_SOUND_SPEC_DEVICES=1 turns both off, for a run that means to use the
# machine's sound card (no spec needs one today).
module DeviceGuard
  # A spec opened a real sound card.
  class Opened < StandardError; end

  # True when the run may use real sound cards (MB_SOUND_SPEC_DEVICES=1).
  def self.devices_allowed?(env = ENV)
    env['MB_SOUND_SPEC_DEVICES'].to_s.match?(/\A(1|true|yes)\z/i)
  end

  # True if a stream on +backend+ (a Symbol, as FastAudio reports it) is
  # no real sound card: miniaudio's null device, or JACK served by a
  # spec's dummy server.
  def self.allowed?(backend, env = ENV)
    return true if backend == :null
    return true if backend == :jack && env['JACK_DEFAULT_SERVER'].to_s.start_with?('mbspec')

    false
  end

  # The error text for a stream on +backend+ (+device+ its name, nil
  # before it opens).
  def self.message(kind, backend, device)
    "a spec opened a sound card #{kind} on #{backend}#{" (#{device.inspect})" if device}: specs use NullOutput, OUTPUT_TYPE=null, " \
      "backends: [:null] (AUDIO_BACKEND=null), or a JackDummy server; MB_SOUND_SPEC_DEVICES=1 allows real devices"
  end

  # miniaudio's backends that reach a machine's sound cards (or its
  # sound server); a name outside the list opens nothing.
  HOST_BACKENDS = %i[coreaudio wasapi dsound winmm alsa pulseaudio jack oss sndio audio4 aaudio opensl webaudio].freeze

  # The first backend of +backends+ (FastAudio's first argument: what a
  # stream will try, in order; nil or empty for the platform's default
  # order) that could open a real sound card, or nil.
  def self.host_backend(backends, env = ENV)
    list = Array(backends).map { |b| b.to_s.delete_prefix(':').to_sym }
    return :default if list.empty?

    list.find { |b| HOST_BACKENDS.include?(b) && !allowed?(b, env) }
  end

  # Prepended to the singleton classes of FastAudio::Playback and
  # FastAudio::Capture: before opening, the backends to try (so a run in
  # a container without a sound card finds what would open one on a
  # Mac), and after, the backend that opened.
  module Check
    def new(*args, **kwargs, &block)
      return super if DeviceGuard.devices_allowed?

      kind = name.split('::').last.downcase
      # (JACK port names, Playback's 14th argument and Capture's 11th: a
      # stream on the shared JACK client, whatever the backend list says)
      names = args[kind == 'playback' ? 13 : 10]
      jack = names.is_a?(Array) && !names.empty?
      if jack ? !DeviceGuard.allowed?(:jack) && (b = :jack) : (b = DeviceGuard.host_backend(args[0]))
        raise DeviceGuard::Opened, DeviceGuard.message(kind, b == :default ? "the platform's default backends" : b, nil)
      end

      stream = super
      return stream if DeviceGuard.allowed?(stream.backend)

      backend = stream.backend
      device = (stream.device_name rescue nil)
      stream.close
      raise DeviceGuard::Opened, DeviceGuard.message(kind, backend, device)
    end
  end

  # Sets the defaults and installs the check (spec_helper, before the
  # first example).
  def self.install!
    return if devices_allowed?

    ENV['OUTPUT_TYPE'] ||= 'null'
    [MB::Sound::FastAudio::Playback, MB::Sound::FastAudio::Capture].each do |c|
      c.singleton_class.prepend(Check) unless c.singleton_class.include?(Check)
    end
  end
end

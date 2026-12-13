# A pretend motorized fader surface on JACK MIDI for the MIDI bridge's
# specs (no hardware here): two ports on this process's JACK client,
# NAME_out (what the surface sends) and NAME_in (what it receives), and a
# thread that answers like a B-Control unit: the universal identity request,
# the global setup request (a short chain with its dead time and transmit
# interval), the snapshot request (its faders' stored values), and every
# BCL line (a reply with the line's index, OK, or an error code for lines
# in #errors).  Everything received is kept with its arrival time.
#
#     surface = FakeSurface.new('mbspec_surface')
#     surface.send_cc(7, 100)
#     surface.received   # => [[time, bytes], ...]
#     surface.close
class FakeSurface
  attr_reader :name, :out, :in

  # Line indexes the surface answers with an error (index => code).
  attr_reader :errors

  def initialize(name = 'surface', dead_time: 100)
    @name = name
    @out = MB::Sound::MIDI::Output.new(port_name: "#{name}_out", api: :jack, same_key: :raw)
    @in = MB::Sound::MIDI::Input.new(port_name: "#{name}_in", api: :jack, queue_size: 8192, max_message: 1 << 20, from_env: false)
    @dead_time = dead_time
    @received = []
    @errors = {}
    @faders = Array.new(8, 0)
    @lock = Mutex.new
    @stop = false
    @thread = Thread.new { run }
    @thread.name = 'fake surface'
  end

  # The JACK names of its source (what a host reads) and destination.
  def source = "#{MB::Sound::Jack.client_name}:#{@name}_out"
  def destination = "#{MB::Sound::Jack.client_name}:#{@name}_in"

  # [[arrival (monotonic seconds), bytes (Integers)], ...]
  def received = @lock.synchronize { @received.dup }

  # Waits until +n+ messages have arrived (at most +timeout+ seconds).
  def wait_for(n, timeout = 5)
    deadline = MB::U.clock_now + timeout
    sleep 0.002 while @lock.synchronize { @received.length } < n && MB::U.clock_now < deadline
    received
  end

  # Sends +bytes+ (Integers) as the surface; returns the monotonic time.
  def send_bytes(bytes)
    t = MB::U.clock_now
    @out.write(bytes)
    t
  end

  def send_cc(number, value, channel: 0) = send_bytes([0xB0 | channel, number, value])

  def close
    @stop = true
    @thread&.join(2)
    @out.close
    @in.close
  end

  private

  def run
    until @stop
      @in.read_raw.each do |_, data|
        bytes = data.bytes
        @lock.synchronize { @received << [MB::U.clock_now, bytes] }
        answer(bytes)
      end
      sleep 0.001
    end
  end

  def answer(bytes)
    if bytes == [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]
      @out.write([0xF0, 0x7E, 0x00, 0x06, 0x02, 0x00, 0x20, 0x32, 0x14, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0xF7])
    elsif bytes[0] == 0xF0 && bytes[1, 3] == MB::Sound::BControl::BEHRINGER
      case bytes[6]
      when 0x41
        ['$rev F1', '$global', "  .deadtime #{@dead_time}", '  .txinterval 1', '$end'].each_with_index do |text, i|
          @out.write(MB::Sound::BControl.line_bytes(text, index: i, device: 0, model: 0x14))
        end
      when 0x43
        @faders.each_with_index { |v, i| @out.write([0xB0, 81 + i, v]) }
      when MB::Sound::BControl::LINE
        l = MB::Sound::BControl.line(bytes)
        code = @errors.fetch(l.index, 0)
        @out.write([0xF0, *MB::Sound::BControl::BEHRINGER, 0, 0x14, MB::Sound::BControl::REPLY, l.index >> 7, l.index & 127, code, 0xF7])
      end
    elsif bytes[0] & 0xF0 == 0xB0 && bytes[1].between?(81, 88)
      @faders[bytes[1] - 81] = bytes[2]
    end
  end
end

# A pretend motorized fader surface on JACK MIDI for the MIDI bridge's
# specs (no hardware here): two ports on this process's JACK client,
# NAME_out (what the surface sends) and NAME_in (what it receives), and a
# thread that answers like a B-Control unit: the universal identity request,
# the global setup request (a short chain with its dead time and transmit
# interval), the snapshot request (its faders' stored values), and every
# BCL line (a reply with the line's index, OK, or an error code for lines
# in #errors).  Everything received is kept with its arrival time.
#
# It also keeps what a host sets: 14-bit NRPN values (#nrpn: by [channel,
# number], channels from 1), LEDs lit by note-on velocity above 63 (#leds),
# and the BCL chain uploaded last (#uploaded, a BControl::Preset); a
# snapshot request then sends the NRPN values it holds (else CCs 81-88), and
# #select_preset sends the uploaded preset's LEARN output (its hello) as a
# unit does when its preset is selected with `.request on`.  A preset
# request ($40 7F) is answered with the uploaded preset's lines (or
# #dump_lines), one every #dump_pace seconds, stopping after
# #dump_stop_after lines (a stall) or not at all with #dump_silent.
#
# A chain without a `$preset` section is a partial upload (#partial_uploads
# counts them): its element sections replace those of the working preset,
# and each fader or encoder it defines again shows its `.default` (0
# without one), as the unit did (hw3-hw5, 2026-12-13: a re-sent encoder
# section resets the encoder; #redefinitions lists them).
#
#     surface = FakeSurface.new('mbspec_surface')
#     surface.send_cc(7, 100)
#     surface.received   # => [[time, bytes], ...]
#     surface.close
class FakeSurface
  attr_reader :name, :out, :in

  # Line indexes the surface answers with an error (index => code).
  attr_reader :errors

  # Line indexes lost on the way, with how often (index => times).
  attr_reader :lost

  # How it answers a preset request (see the class comment).
  attr_accessor :dump_lines, :dump_pace, :dump_stop_after, :dump_silent

  # Whole presets and partial chains received.
  def uploads = @lock.synchronize { @uploads }
  def partial_uploads = @lock.synchronize { @partial_uploads }

  # [[kind, number, value it shows], ...] of partial uploads, in order.
  def redefinitions = @lock.synchronize { @redefinitions.dup }

  def initialize(name = 'surface', dead_time: 100)
    @name = name
    @out = MB::Sound::MIDI::Output.new(port_name: "#{name}_out", api: :jack, same_key: :raw)
    @in = MB::Sound::MIDI::Input.new(port_name: "#{name}_in", api: :jack, queue_size: 8192, max_message: 1 << 20, from_env: false)
    @dead_time = dead_time
    @received = []
    @frames = []
    @errors = {}
    @lost = {}
    @faders = Array.new(8, 0)
    @nrpn = {}
    @selected = {}
    @leds = {}
    @lines = []
    @working = []
    @uploads = 0
    @partial_uploads = 0
    @redefinitions = []
    @uploaded = nil
    @dump_lines = nil
    @dump_pace = 0.0
    @dump_stop_after = nil
    @dump_silent = false
    @dumper = nil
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

  # [[JACK frame time it arrived on, bytes (Integers)], ...]: when the unit
  # would have each message (timed output, MIDI::Feedback).
  def frames = @lock.synchronize { @frames.dup }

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

  # Sends a 14-bit NRPN as the unit does (99, 98, 6, 38; +channel+ from 1).
  def send_nrpn(number, value, channel: 16)
    st = 0xB0 | (channel - 1)
    [[st, 99, number >> 7], [st, 98, number & 127], [st, 6, value >> 7], [st, 38, value & 127]].each { |m| @out.write(m) }
  end

  # Presses (+on+ true) or releases a NOTE button (+channel+ from 1).
  def send_note(note, on, channel: 16) = send_bytes([0x90 | (channel - 1), note, on ? 127 : 0])

  # NRPN values a host set: { [channel, number] => value }.
  def nrpn = @lock.synchronize { @nrpn.dup }

  # LEDs a host lit: { [channel, note] => true/false }.
  def leds = @lock.synchronize { @leds.dup }

  # The preset uploaded last (a BControl::Preset), or nil.
  def uploaded = @lock.synchronize { @uploaded }

  # Sends the uploaded preset's LEARN output (the unit's preset selected).
  def select_preset
    bytes = uploaded&.learn_output or return
    @out.write(bytes)
  end

  def close
    @stop = true
    @thread&.join(2)
    @dumper&.join(5)
    @out.close
    @in.close
  end

  private

  # Answers a preset request on a thread of its own (paced lines).
  def dump_preset
    lines = @dump_lines || @lock.synchronize { @working.dup }
    return if lines.empty?

    lines = lines.first(@dump_stop_after) if @dump_stop_after
    @dumper&.join(5)
    @dumper = Thread.new do
      lines.each_with_index do |text, i|
        break if @stop

        @out.write(MB::Sound::BControl.line_bytes(text, index: i, device: 0, model: 0x14))
        sleep @dump_pace if @dump_pace > 0 # (the device's own pace, not a wait in a spec)
      end
    end
  end

  # (under the lock) A whole chain arrived: a preset, or a partial upload.
  def take_chain
    if @lines.any? { |t| t.strip == '$preset' }
      @uploads += 1
      @working = @lines.dup
    else
      @partial_uploads += 1
      sections(@lines).each do |head, rows|
        at = @working.index { |t| t.strip == head }
        if at
          stop = ((at + 1)...@working.length).find { |j| @working[j].lstrip.start_with?('$') } || @working.length
          @working[at...stop] = [head, *rows]
        else
          @working.insert(@working.rindex { |t| t.strip == '$end' } || @working.length, head, *rows)
        end
        kind, n = head.delete('$').split
        next unless %w[encoder fader].include?(kind)

        e = MB::Sound::BControl::Preset.parse("$rev F1\n#{head}\n#{rows.join("\n")}\n$end\n").element(kind.to_sym, n.to_i)
        value = e[:default].to_i
        @nrpn[[e.channel, e.nrpn]] = value if e.nrpn
        @redefinitions << [kind.to_sym, n.to_i, value]
      end
    end
    @uploaded = (MB::Sound::BControl::Preset.parse(@working.join("\n")) rescue nil)
  end

  # [[section head, [rows]], ...] of a chain's element sections.
  def sections(lines)
    out = []
    lines.each do |t|
      if t.strip.match?(/\A\$(encoder|button|fader)\s+\d+/)
        out << [t.strip, []]
      elsif t.lstrip.start_with?('$')
        out << nil
      elsif out.last
        out.last[1] << t
      end
    end
    out.compact
  end

  def run
    until @stop
      @in.read_raw.each do |frame, data|
        bytes = data.bytes
        @lock.synchronize do
          @received << [MB::U.clock_now, bytes]
          @frames << [frame, bytes]
        end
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
      when 0x40
        dump_preset if bytes[7] == 0x7F && !@dump_silent
      when 0x41
        ['$rev F1', '$global', "  .deadtime #{@dead_time}", '  .txinterval 1', '$end'].each_with_index do |text, i|
          @out.write(MB::Sound::BControl.line_bytes(text, index: i, device: 0, model: 0x14))
        end
      when 0x43
        values = @lock.synchronize { @nrpn.dup }
        if values.empty?
          @faders.each_with_index { |v, i| @out.write([0xB0, 81 + i, v]) }
        else
          values.each { |(ch, n), v| send_nrpn(n, v, channel: ch) }
        end
      when MB::Sound::BControl::LINE
        l = MB::Sound::BControl.line(bytes)
        return @lost[l.index] -= 1 if @lost.fetch(l.index, 0) > 0

        code = @errors.fetch(l.index, 0)
        @lock.synchronize do
          @lines = [] if l.index == 0
          @lines << l.text
          take_chain if l.text.strip == '$end'
        end
        @out.write([0xF0, *MB::Sound::BControl::BEHRINGER, 0, 0x14, MB::Sound::BControl::REPLY, l.index >> 7, l.index & 127, code, 0xF7])
      end
    elsif bytes[0] & 0xF0 == 0xB0 && [99, 98, 6, 38].include?(bytes[1])
      ch = (bytes[0] & 15) + 1
      sel = (@selected[ch] ||= [0, 0, 0])
      case bytes[1]
      when 99 then sel[0] = bytes[2]
      when 98 then sel[1] = bytes[2]
      when 6 then sel[2] = bytes[2]
      when 38 then @lock.synchronize { @nrpn[[ch, (sel[0] << 7) | sel[1]]] = (sel[2] << 7) | bytes[2] }
      end
    elsif bytes[0] & 0xF0 == 0x90
      @lock.synchronize { @leds[[(bytes[0] & 15) + 1, bytes[1]]] = bytes[2] > 63 }
    elsif bytes[0] & 0xF0 == 0xB0 && bytes[1].between?(81, 88)
      @faders[bytes[1] - 81] = bytes[2]
    end
  end
end

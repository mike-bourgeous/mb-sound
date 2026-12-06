require 'open3'

# The shared JACK client's side of reconnecting (reconnect-1): the
# connections of its ports, remembered as the server announces them and
# kept through a server that went away; a new client after the server comes
# back; and the ports' objects reporting that they stopped.  The server is
# ended and started again under a child process (a crash fails the example
# instead of ending the suite), which prints what it sees.
RSpec.describe('the shared JACK client across a server restart', :aggregate_failures) do
  # (the server starts before the example, so the wait for another spec
  # process's JACK dummy server, which holds JackDummy's lock, isn't counted
  # in the example's time budget)
  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }
  before(:each) { skip @jack_error if @jack_error }

  RECONNECT_CHILD = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    FA = MB::Sound::FastAudio
    say = ->(text) { puts text; STDOUT.flush }
    wait = ->(what, &cond) {
      deadline = MB::U.clock_now + 10
      done = false
      sleep 0.01 until (done = cond.call) || MB::U.clock_now > deadline
      say.("timeout: #{what}") unless done
    }

    FA.jack_open('mbspec_rc')
    pb = FA::Playback.new([:jack], -1, 'mbspec_rc', 2, 2, 48000, 0, 0, 2048, 0, -1, false, 0, %w[out_1 out_2], nil)
    min = FA::JackMIDIInput.new('mbspec_rc', 'midi_in', 4096)
    mout = FA::JackMIDIOutput.new('mbspec_rc', 'midi_out', 4096)
    other = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_other', nil, 'out')
    FA.jack_connect('mbspec_rc:out_1', 'system:playback_1')
    FA.jack_connect('mbspec_rc:midi_out', 'mbspec_rc:midi_in')
    FA.jack_connect('mbspec_other:out', 'mbspec_rc:midi_in') # (made by "someone else")
    FA.jack_connect('mbspec_rc:out_2', 'system:playback_2')
    FA.jack_disconnect('mbspec_rc:out_2', 'system:playback_2') # (rewired: forgotten)
    wait.('remembered') { FA.jack_remembered.length == 3 }
    say.("before #{FA.jack_remembered.sort.inspect} gen #{FA.jack_generation} lost #{FA.jack_lost?}")
    gets

    wait.('lost') { FA.jack_lost? }
    say.("lost #{FA.jack_lost?} stopped #{pb.stopped?} remembered #{FA.jack_remembered.length}")
    begin
      pb.write([Numo::SFloat.zeros(64), Numo::SFloat.zeros(64)])
    rescue FA::Error => e
      say.("write #{e.message}")
    end
    begin
      FA.jack_open('mbspec_rc', false)
    rescue FA::Error => e
      say.("open while lost: #{e.message}")
    end
    FA.jack_close
    # (besides the wall time, the CPU time this process used and how long
    # its main thread waited for a CPU, so a slow attempt says whether it
    # was blocked inside libjack, starved, or busy: 3.01 s once in a full
    # suite, 10-11 ms in 25 runs of this file alone, 2026-12-06)
    waited = -> { File.read('/proc/self/schedstat').split[1].to_i / 1e9 rescue 0.0 }
    t = MB::U.clock_now
    cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
    w = waited.call
    begin
      FA.jack_open('mbspec_rc', false)
    rescue FA::Error => e
      say.("open without a server: #{e.message} in #{(MB::U.clock_now - t).round(2)} s " \
           "(cpu #{(Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu).round(3)} s, waiting for a CPU #{(waited.call - w).round(3)} s)")
    end
    say.("kept #{FA.jack_remembered.length}")
    gets

    FA.jack_open('mbspec_rc', false)
    say.("reopened #{FA.jack_info[:client_name]} gen #{FA.jack_generation} lost #{FA.jack_lost?} kept #{FA.jack_remembered.length}")
    pb.close
    pb2 = FA::Playback.new([:jack], -1, 'mbspec_rc', 2, 2, 48000, 0, 0, 2048, 0, -1, false, 0, %w[out_1 out_2], nil)
    say.("new ports #{pb2.jack_ports.inspect}")
    FA.jack_connect('mbspec_rc:out_1', 'system:playback_1')
    FA.jack_disconnect('mbspec_rc:out_1', 'system:playback_1')
    FA.jack_forget('midi_out', 'mbspec_rc:midi_in')
    # (the server announces the disconnection on its notification thread,
    # which can come after jack_disconnect sees the graph change: slower
    # under Valgrind)
    wait.('the disconnection announced') { FA.jack_remembered.none? { |port, _, _| port == 'out_1' } }
    say.("after #{FA.jack_remembered.sort.inspect}")
    pb2.close
    min.close
    mout.close
    FA.jack_open('mbspec_rc')
    FA.jack_close
    say.("closed #{FA.jack_remembered.length}")
  RUBY

  it 'remembers connections through a server that went away, and opens a new client when it is back' do
    lib = File.expand_path('../../../../lib', __dir__)
    Open3.popen3(RbConfig.ruby, '-I', lib, '-e', RECONNECT_CHILD) do |stdin, stdout, stderr, thread|
      err = Thread.new { stderr.read }
      before = stdout.gets
      expect(before).to eq(
        'before [["midi_in", "mbspec_other:out", false], ["midi_out", "mbspec_rc:midi_in", true], ' \
        "[\"out_1\", \"system:playback_1\", true]] gen 1 lost false\n"
      ), -> { err.join(30)&.value.to_s }

      JackDummy.kill_server
      stdin.puts 'go'
      expect(stdout.gets).to eq("lost true stopped true remembered 3\n")
      expect(stdout.gets).to eq("write The audio device stopped\n")
      expect(stdout.gets).to eq("open while lost: The JACK server closed the connection\n")
      gone = stdout.gets
      expect(gone).to start_with('open without a server: Could not connect to a JACK server')
      expect(gone[/in ([\d.]+) s/, 1].to_f).to be < 1, "one attempt, not 3 s of retries: #{gone}"
      expect(stdout.gets).to eq("kept 3\n")

      expect(JackDummy.restart_server).to eq(nil)
      stdin.puts 'go'
      stdin.close
      expect(stdout.gets).to eq("reopened mbspec_rc gen 2 lost false kept 3\n")
      expect(stdout.gets).to eq("new ports [\"mbspec_rc:out_1\", \"mbspec_rc:out_2\"]\n")
      expect(stdout.gets).to eq("after [[\"midi_in\", \"mbspec_other:out\", false]]\n")
      expect(stdout.gets).to eq("closed 0\n")
      st = thread.value
      expect(st.success?).to eq(true), "#{st.inspect}\n#{err.value.lines.first(40).join}"
      expect(err.value).not_to match(/Cannot read socket|CheckRes error|JackSocketClientChannel/)
    end
  end
end

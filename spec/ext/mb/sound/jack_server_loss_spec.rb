require 'open3'

# Closing JACK clients after their server is gone (fix-flaky-1104).  Once a
# client of a process loses its server, libjack's next jack_client_open in
# that process ("Jack server was closed but clients are still allocated,
# cleanup...") closes and deletes every client the process still has, so a
# close afterwards read a deleted client: batch 13's suite segfaulted in
# jack_deactivate closing a FastMIDI output after its stalled dummy server
# dropped it, and FastAudio.jack_close crashed in jack_client_close the same
# way.  Each case runs in a child process (a crash fails the example instead
# of ending the suite) with a server of its own, ended between the opens
# and the closes.
RSpec.describe('JACK clients after their server is gone', :aggregate_failures) do
  # (the server starts before the examples, so the wait for another spec
  # process's JACK dummy server, which holds JackDummy's lock, isn't counted
  # in their time budgets; each example ends it, so the next one starts it
  # again under the same lock and name)
  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }
  before(:each) do
    skip @jack_error if @jack_error
    reason = JackDummy.running? ? nil : JackDummy.restart_server
    skip "the JACK dummy server did not restart: #{reason}" if reason
  end

  JACK_LOSS_CHILD = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    midi = ARGV[0] == 'midi'
    out = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_lost_out', nil, 'out') if midi
    MB::Sound::FastAudio.jack_open('mbspec_lost_audio') unless midi
    puts 'open'
    STDOUT.flush
    STDIN.gets
    if midi
      sleep 0.3 # (its client's thread reads the end of the server)
    else
      deadline = MB::U.clock_now + 5
      sleep 0.01 until MB::Sound::FastAudio.jack_info.nil? || MB::U.clock_now > deadline
      puts "lost #{MB::Sound::FastAudio.jack_info.nil?}"
    end
    # (any open now makes libjack delete this process's clients: here, the
    # listing's client)
    p MB::Sound::FastMIDI.input_ports(:jack, 'mbspec_lost_list')
    out&.close
    MB::Sound::FastAudio.jack_close
    puts 'closed'
  RUBY

  # segv-hunt-2: what the reconnect watch's look reads (the client's name
  # through jack_info, its ports' names and connections, the port list, the
  # remembered connections), read without pause while the server goes away.
  # A reader that checked the client was open and then asked for its name
  # got NULL once the loss landed between, and made a String of it (a
  # segfault in about 1 of 60 kills of PipeWire inside the look).  The race
  # is too narrow to fail here on every run: this keeps the reads crossing a
  # loss in every suite run.
  READS_CHILD = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    fa = MB::Sound::FastAudio
    pb = fa::Playback.new(nil, -1, 'mbspec_lost_audio', 2, 2, 48000, 0, 0, 2048, 0, 2, false, 0, ['out_1', 'out_2'])
    ports = pb.jack_ports
    reads = 0
    lost_at = nil
    reader = Thread.new do
      until fa.jack_lost?
        fa.jack_info&.fetch(:client_name)
        pb.jack_ports.each { |p| fa.jack_connections(p) }
        fa.jack_ports(nil, nil, 0)
        fa.jack_remembered
        reads += 1
      end
      lost_at = reads
      100.times { fa.jack_info; pb.jack_ports; ports.each { |p| fa.jack_connections(p) } } # (and after)
    end
    deadline = MB::U.clock_now + 20
    sleep 0.001 until reads > 0 || !reader.alive? || MB::U.clock_now > deadline # (else a busy machine loses the server before the first read)
    puts 'open'
    STDOUT.flush
    STDIN.gets
    reader.join(10) or raise 'the reads never saw the loss'
    puts "reads #{lost_at > 0} lost #{fa.jack_lost?} info #{fa.jack_info.inspect}"
    pb.close
    fa.jack_close
    puts 'closed'
  RUBY

  # segv-hunt-2: the shutdown callback (a JACK thread) tells each attached
  # output it is gone, and the first one's writer may close it at once: the
  # close swapped the unit list and freed the old one under the callback's
  # loop.  The callback sleeps after each unit here, so the close lands in
  # that loop; it now waits until the callback is done with the list.
  DETACH_CHILD = <<~'RUBY'.freeze
    require 'bundler/setup'
    require 'mb-sound'
    fa = MB::Sound::FastAudio
    pb = fa::Playback.new(nil, -1, 'mbspec_lost_audio', 1, 1, 48000, 0, 0, 2048, 0, 2, false, 0, ['out_1'])
    other = fa::Playback.new(nil, -1, 'mbspec_lost_audio', 1, 1, 48000, 0, 0, 2048, 0, 2, false, 0, ['out_2'])
    fa.jack_stall_shutdown(500_000)
    puts 'open'
    STDOUT.flush
    STDIN.gets
    deadline = MB::U.clock_now + 5
    sleep 0.001 until fa.jack_lost? || MB::U.clock_now > deadline
    t = MB::U.clock_now
    pb.close # (while the callback sleeps after telling the first output)
    puts "lost #{fa.jack_lost?} close waited #{(MB::U.clock_now - t).round(3)}"
    sleep 1.1 # (the callback's loop ends while the process lives, so ASan or Valgrind would see it read a freed list)
    other.close
    fa.jack_close
    puts 'closed'
  RUBY

  # Runs JACK_LOSS_CHILD with +mode+ (or +code+), ending the server once it
  # has opened its client.  Returns [stdout, stderr, status].
  def lose_server(mode, code = JACK_LOSS_CHILD)
    lib = File.expand_path('../../../../lib', __dir__)
    Open3.popen3(RbConfig.ruby, '-I', lib, '-e', code, mode) do |stdin, stdout, stderr, thread|
      err = Thread.new { stderr.read }
      line = stdout.gets
      expect(line).to eq("open\n"), -> { err.join(30)&.value.to_s } # (stderr only on a failure: it ends with the child)
      st = JackDummy.kill_server
      expect(st.success? || st.signaled?).to eq(true)
      stdin.puts 'go'
      stdin.close
      out = stdout.read
      [line + out, err.value, thread.value]
    end
  end

  # (a crash's whole stderr in the failure: Ruby's [BUG] report, its
  # backtraces, and the memory map; segv-hunt-2)
  it 'closes a FastMIDI output whose server ended' do
    out, err, st = lose_server('midi')
    expect(st.success?).to eq(true), "#{st.inspect}\n#{out}\n#{err}"
    expect(out).to end_with("[]\nclosed\n")
  end

  it 'closes the shared FastAudio client whose server ended' do
    out, err, st = lose_server('audio')
    expect(st.success?).to eq(true), "#{st.inspect}\n#{out}\n#{err}"
    expect(out).to eq("open\nlost true\n[]\nclosed\n")
  end

  it 'reads what the reconnect watch reads while its server goes away' do
    out, err, st = lose_server('reads', READS_CHILD)
    expect(st.success?).to eq(true), "#{st.inspect}\n#{out}\n#{err}"
    expect(out).to eq("open\nreads true lost true info nil\nclosed\n")
  end

  it 'closes an output while the shutdown callback still tells the others' do
    out, err, st = lose_server('detach', DETACH_CHILD)
    expect(st.success?).to eq(true), "#{st.inspect}\n#{out}\n#{err}"
    expect(out).to match(/\Aopen\nlost true close waited ([\d.]+)\nclosed\n\z/)
    expect(out[/waited ([\d.]+)/, 1].to_f).to be >= 0.3 # (until the callback was done with the list: its 0.5 s sleeps, less the wait for the loss)
  end

  # The class of the first: a String made straight from a libjack answer,
  # which may be NULL once the server is gone.
  it 'makes no Ruby String straight from a JACK call' do
    src = Dir[File.expand_path('../../../../ext/mb/sound/fast_audio/*.c', __dir__)].to_h { |f| [File.basename(f), File.read(f)] }
    offenders = src.flat_map { |file, text|
      text.lines.each_with_index.filter_map { |l, i| "#{file}:#{i + 1}: #{l.strip}" if l.match?(/_new_cstr\(\s*(mb_jack_\w+|jack\.\w+)\(/) }
    }
    expect(offenders).to eq([])
  end
end

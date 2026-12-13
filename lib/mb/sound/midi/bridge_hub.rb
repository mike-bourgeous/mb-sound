require 'fileutils'

module MB
  module Sound
    module MIDI
      module Bridge
        # The bridge's local half (see MIDI::Bridge; `midi_bridge.rb --hub`
        # runs it, usually as the host's COMMAND): reads the host's lines
        # on +link_in+, offers the bridged device through a Unix socket in
        # Bridge.dir (with an info file beside it, which MIDI::Ports reads),
        # gives every reading client each message line, passes clients'
        # sends to the host with ids of its own, and routes the host's
        # answers back.  One thread, one IO.select loop.
        class Hub
          # Bytes queued for one client before the hub drops it (a client
          # that stopped reading).
          MAX_CLIENT_PENDING = 8 * 1024 * 1024

          attr_reader :header, :socket_path, :ended

          # +save+: a path to keep the link in (an event log: the host's
          # lines, refusals, and what was sent).
          def initialize(link_in: $stdin, link_out: $stdout, dir: Bridge.dir, save: nil, err: $stderr, header_timeout: 60)
            @link = LineIO.new(link_in, link_out)
            @dir = dir
            @err = err
            @save_path = save
            @save = nil
            @header_timeout = header_timeout
            @clients = {}
            @routes = {}
            @next_id = 0
            @ended = nil
            @server = nil
            @socket_path = nil
            @info_path = nil
            @info = nil
            @device_line = nil
            @wake_r, @wake_w = IO.pipe
          end

          # Runs until the host ends the link or #stop.  Returns the reason.
          def run
            @header = Bridge.await_header(@link, @header_timeout, what: "the bridge's host")
            @header_text = "#{JSON.generate(@header)}\n"
            open_socket
            if @save_path
              @save, used = Internal.create_free(@save_path)
              @save_path = used
              @save.write(@header_text)
            end
            @link.write_line({ 'bridge' => 'hello', 'version' => VERSION, 'role' => 'hub', 'where' => 'a Unix socket' })
            @link.flush(2.0)
            say "offering #{PREFIX}#{@header.dig('bridge', 'in')} on this machine (#{@socket_path})"
            link_lines # (lines that came with the header)
            loop_once until @ended
            @ended
          ensure
            shutdown
          end

          # Ends the run (signal handlers, other threads).
          def stop(reason = 'the hub stopped')
            @ended ||= reason
            @wake_w.write_nonblock('.', exception: false)
          rescue IOError
            nil
          end

          # The number of connected clients.
          def client_count = @clients.length

          private

          def say(text)
            @err.puts("midi bridge hub: #{text}")
          end

          # The socket and its info file (MIDI::Bridge.hubs).
          def open_socket
            FileUtils.mkdir_p(@dir, mode: 0o700)
            b = @header['bridge']
            slug = b['in'].to_s.downcase.gsub(/[^a-z0-9]+/, '-').gsub(/\A-|-\z/, '')[0, 40]
            slug = 'device' if slug.empty?
            @socket_path = File.join(@dir, "#{slug}.sock")
            if File.exist?(@socket_path)
              live = begin
                UNIXSocket.new(@socket_path).close
                true
              rescue SystemCallError
                false
              end
              raise Error, "a hub for #{b['in']} already runs here (#{@socket_path})" if live

              File.unlink(@socket_path)
            end
            @server = UNIXServer.new(@socket_path)
            @info_path = File.join(@dir, "#{slug}.json")
            @info = { 'version' => VERSION, 'pid' => Process.pid, 'socket' => @socket_path, 'slug' => slug,
                      'in' => b['in'], 'out' => b['out'], 'api' => b['api'], 'device' => 'present' }
            write_info
          end

          # The info file (MIDI::Bridge.hubs reads it), written whole.
          def write_info
            tmp = "#{@info_path}.#{Process.pid}.tmp"
            File.write(tmp, JSON.generate(@info))
            File.rename(tmp, @info_path)
          end

          # The host says its device went or came back: the info file (port
          # listings leave a gone device out), every client, the terminal.
          def device_state(h, text)
            gone = h['state'] == 'gone'
            @info['device'] = gone ? 'gone' : 'present'
            write_info
            @device_line = gone ? text : nil
            @clients.each_key { |s| send_client(s, text) }
            @save&.write(text)
            say(gone ? "the host says #{h['reason'] || DEVICE_GONE}; #{PREFIX}#{@header.dig('bridge', 'in')} is out of the port lists until it is back" : "the host says the device is back: #{PREFIX}#{@header.dig('bridge', 'in')} is listed again")
          end

          def loop_once
            reads = [@link.reader, @server, @wake_r, *@clients.keys]
            writes = []
            writes << @link.writer if @link.pending > 0
            @clients.each { |s, c| writes << s if c[:io].pending > 0 }
            ready = IO.select(reads, writes, nil, 1.0)
            return unless ready

            ready[1].each { |io| io == @link.writer ? @link.flush_some : flush_client(io) }
            ready[0].each do |io|
              if io == @link.reader
                link_lines
              elsif io == @server
                accept
              elsif io == @wake_r
                @wake_r.read_nonblock(64, exception: false)
              elsif @clients.key?(io)
                client_lines(io)
              end
            end
          end

          def link_lines
            @link.read_lines.each do |h, text|
              if h['bytes'].is_a?(String)
                @clients.each { |s, c| send_client(s, text) if c[:wants] == 'in' }
                @save&.write(text)
              else
                case h['bridge']
                when 'ok', 'refused'
                  sock, id = @routes.delete(h['id'])
                  if sock && @clients.key?(sock)
                    send_client(sock, "#{JSON.generate(h.merge('id' => id))}\n")
                  end
                  @save&.write(text) if h['bridge'] == 'refused'
                when 'bye'
                  stop("the host ended: #{h['reason']}")
                when 'device'
                  device_state(h, text)
                else
                  if h.key?('notice')
                    @clients.each_key { |s| send_client(s, text) }
                    @save&.write(text)
                  end
                end
              end
            end
            stop('the link closed (the host ended)') if @link.eof?
          end

          def accept
            sock = @server.accept_nonblock(exception: false)
            return if sock == :wait_readable

            @clients[sock] = { io: LineIO.new(sock), wants: nil, pid: nil }
          end

          def client_lines(sock)
            c = @clients[sock]
            c[:io].read_lines.each do |h, _text|
              if h['bytes'].is_a?(String)
                id = (@next_id += 1)
                @routes[id] = [sock, h['id']]
                @link.write_line(h.merge('id' => id))
                @save&.write("#{JSON.generate({ 'sent' => h['bytes'], 'time' => h['time'], 'client' => c[:pid] })}\n")
              elsif h['bridge'] == 'client'
                c[:wants] = h['wants'] == 'in' ? 'in' : 'out'
                c[:pid] = h['pid']
                send_client(sock, @header_text)
                send_client(sock, @device_line) if @device_line # (a client's first look tells the truth)
                announce
              end
            end
            drop(sock) if c[:io].eof?
          end

          def send_client(sock, text)
            c = @clients[sock] or return
            c[:io].write_line(nil, text)
            if c[:io].broken?
              drop(sock)
            elsif c[:io].pending > MAX_CLIENT_PENDING
              say "dropped a client (process #{c[:pid] || '?'}) that stopped reading"
              drop(sock)
            end
          end

          def flush_client(sock)
            c = @clients[sock] or return
            c[:io].flush_some
            drop(sock) if c[:io].broken?
          end

          def drop(sock)
            c = @clients.delete(sock) or return
            @routes.delete_if { |_, (s, _)| s == sock }
            c[:io].close
            announce
          end

          # Tells the host how many clients are connected.
          def announce
            @link.write_line({ 'bridge' => 'clients', 'count' => @clients.length })
          end

          def shutdown
            reason = @ended || 'the hub stopped'
            bye = "#{JSON.generate({ 'bridge' => 'bye', 'reason' => reason })}\n"
            @clients.each_key do |s|
              io = @clients[s][:io]
              io.write_line(nil, bye)
              io.flush(0.3)
              io.close
            end
            @clients.clear
            @server&.close
            remove_files
            unless @link.eof? || @link.broken?
              @link.write_line({ 'bridge' => 'bye', 'reason' => reason })
              @link.flush(0.5)
            end
            @save&.close
            [@wake_r, @wake_w].each { |io| io.close unless io.closed? }
            say "ended (#{reason})#{"; the link is saved in #{@save_path}" if @save}" if @header
          rescue IOError, SystemCallError
            nil
          end

          def remove_files
            [@socket_path, @info_path].compact.each do |p|
              File.unlink(p) if File.exist?(p) || File.socket?(p)
            rescue SystemCallError
              nil
            end
          end
        end
      end
    end
  end
end

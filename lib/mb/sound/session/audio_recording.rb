module MB
  module Sound
    class Session
      # Records the master bus (what the Session writes to its output,
      # after master effects and master gain) to an audio file, from an
      # exact frame to an exact frame (see #record_audio and
      # design/notes/arrangement.md, Recording).  The render thread only
      # copies each buffer onto a queue; a writer thread sends it to ffmpeg.
      module AudioRecording
        # One recording of the master bus.  +start_frame+ and +stop_frame+
        # are session frames (+stop_frame+ nil while recording); +frames+
        # is how many have been queued so far, +written+ how many of them the
        # output has taken, and +peak+ the highest absolute sample.
        class Recorder
          attr_reader :path, :start_frame, :stop_frame, :frames, :written, :peak, :channels, :sample_rate

          # Why the file isn't whole, or nil.
          attr_accessor :problem

          # Opens +output+ (an object with #write and #close; by default an
          # ffmpeg file output for +path+).
          def initialize(path, channels:, sample_rate:, output: nil, overwrite: false)
            @path = path
            @channels = channels
            @sample_rate = sample_rate
            @output = output || MB::Sound.file_output(path, channels: channels, sample_rate: sample_rate, overwrite: overwrite)
            @queue = Thread::Queue.new
            @frames = 0
            @written = 0
            @peak = 0.0
            @start_frame = nil
            @stop_frame = nil
            @finished = false
            # (no ensure: where the program ends without waiting for this
            # thread, a close here would wait for ffmpeg for ever, since the
            # thread that hears of ffmpeg's end is gone by then; the pipe
            # closes with the program, and ffmpeg ends the file by itself)
            @thread = Thread.new do
              while (bufs = @queue.pop)
                @output.write(bufs)
                @written += bufs[0].length
              end
              @frames == 0 && @output.respond_to?(:discard) ? discard : @output.close
            rescue => e
              fail_with(e)
            end
            @thread.name = 'MB::Sound recorder'
          end

          # Starts recording on session frame +frame+ (render thread).
          def start(frame)
            @start_frame = frame
          end

          # Stops recording before session frame +frame+ (render thread).
          def stop(frame)
            @stop_frame = frame if @stop_frame.nil? || frame < @stop_frame
          end

          # True once the last frame was queued (see #wait).
          def finished?
            @finished
          end

          # The recording's length in seconds so far.
          def seconds
            @frames.to_f / @sample_rate
          end

          # Queues the part of +mix+ (Arrays of samples per channel starting
          # at session frame +frame+) between the start and stop frames.
          # Returns true once the recording is finished.
          def write(mix, frame)
            return true if @finished
            return false if @start_frame.nil?

            n = mix[0].length
            from = MB::M.max(@start_frame - frame, 0)
            to = @stop_frame ? MB::M.min(@stop_frame - frame, n) : n
            if to > from
              bufs = Array.new(@channels) { |c| mix[c % mix.length][from...to].dup }
              @peak = MB::M.max(@peak, bufs.map { |b| b.abs.max }.max.to_f)
              @frames += to - from
              @queue << bufs unless @problem # (nothing takes them any more)
            end

            finish if @stop_frame && frame + n >= @stop_frame
            @finished
          end

          # Stops writing; the file is closed once the writer catches up.
          def finish
            return if @finished
            @finished = true
            @queue << nil
          end

          # Waits for the file to be written and closed, up to +timeout+
          # seconds (nil: as long as it takes).
          def wait(timeout = nil)
            finish
            @thread.join(timeout)
            self
          end

          # True once the file is written and closed (or failed: #problem).
          def written?
            !@thread.alive?
          end

          # Seconds of the recording the output hasn't taken yet.
          def seconds_left
            (@frames - @written).to_f / @sample_rate
          end

          def to_s
            "#{@path} (#{MB::M.sigfigs(seconds, 4)} s#{@finished ? '' : ', recording'}, peak #{MB::M.sigfigs(20 * Math.log10(MB::M.max(@peak, 1e-12)), 3)} dBFS" \
              "#{"; NOT WHOLE: #{@problem}" if @problem})"
          end

          private

          # Ends a recording that got no audio, without making its file (or
          # touching one that was there), and says so.
          def discard
            @output.discard
            why = @start_frame ? 'it stopped where it started' : 'its start never came'
            warn "#{@path} wasn't recorded: #{why}, so nothing was written"
          end

          # Keeps and says why the file isn't whole (recorder thread).
          def fail_with(error)
            said = error.message.delete_prefix("Writing to #{File.expand_path(@path)} failed: ")
            @problem = error.instance_of?(RuntimeError) ? said : "#{error.class}: #{said}"
            warn "Recording to #{@path} failed, so the file isn't whole: #{@problem}"
            @output.close rescue nil # (after a failed write: ffmpeg ends)
          end
        end

        # Waits for recordings to be written where a Session closes, saying
        # so when it takes a while.  While any audio is queued here there is
        # no time limit: a sleeping disk or a network folder may come back,
        # and only a second Ctrl-C gives the rest up.  Once ffmpeg has all of
        # it, the wait may end: ffmpeg outlives the program and finishes the
        # file.
        module Finish
          # Seconds before the first line, and between the later ones.
          QUIET = 1
          AGAIN = 15

          # Seconds ffmpeg gets to finish the files once it has all the audio.
          STUCK = 30

          # Seconds after the first Ctrl-C's line in which another one still
          # counts as the first (nobody has read the line yet).
          GRACE = 0.5

          class << self
            # Finishes +recorders+, all of them before waiting for any.
            def wait(recorders)
              recorders.each(&:finish)
              return if recorders.all?(&:written?)
              with_signals { |signals| wait_for(recorders, signals) }
            end

            private

            def wait_for(recorders, signals)
              started = last = MB::U.clock_now
              idle = 0
              first = progress = recorders.sum(&:written)
              say_at = started + QUIET
              asked = nil
              until (left = recorders.reject(&:written?)).empty?
                left.first.wait(0.05)
                now = MB::U.clock_now
                taken = recorders.sum(&:written)
                done = taken + recorders.count(&:written?)
                # (a machine that slept, or a Ctrl-Z, counts as one second)
                all_taken = left.all? { |r| r.written == r.frames }
                idle = all_taken && done == progress ? idle + MB::M.min(now - last, 1) : 0
                progress, last = done, now
                return give_up(left) { "ffmpeg has all of it, but hadn't finished the file after #{STUCK} s" } if idle >= STUCK

                if signals.delete(:INT)
                  return give_up(left) { |r| "given up (a second Ctrl-C) with #{clock(r.seconds - r.seconds_left)} of #{clock(r.seconds)} written" } if asked && now - asked >= GRACE
                  next if asked
                  say "Ctrl-C: #{status(left, taken - first, now - started)}; another Ctrl-C gives up what is left"
                  asked = now
                elsif now >= say_at
                  say "#{status(left, taken - first, now - started)} (#{asked ? 'another Ctrl-C' : 'Ctrl-C twice'} gives up what is left)"
                else
                  next
                end
                # (the next line's estimate is from here on: none while nothing moves)
                first, started, say_at = taken, now, now + AGAIN
              end
            end

            # "still writing a.flac: 8:10 of 10:00 to go, about 7 s"
            def status(left, taken, seconds)
              names = left.first(3).map { |r| File.basename(r.path) }.join(', ')
              names += " and #{left.length - 3} more" if left.length > 3
              to_go = left.sum(&:seconds_left)
              return "waiting for ffmpeg to finish #{names}" unless to_go > 0

              about = ", about #{(left.sum { |r| r.frames - r.written } * seconds / taken).ceil} s" if taken > 0
              "still writing #{names}: #{clock(to_go)} of #{clock(left.sum(&:seconds))} to go#{about}"
            end

            # Ends the wait; the block says why for a Recorder.
            def give_up(left)
              left.each do |r|
                r.problem = yield(r)
                say "#{r.path} may not be whole: #{r.problem}"
              end
            end

            def clock(seconds) = format('%d:%02d', *seconds.floor.divmod(60))

            # (the terminal may be gone)
            def say(text)
              warn text
            rescue SystemCallError, IOError
              nil
            end

            # Yields an Array that Ctrl-C, TERM, and HUP (a closed terminal)
            # add their names to instead of ending the wait.  The first of
            # them is sent again after it (TERM or HUP before Ctrl-C), to do
            # what it would have done.
            def with_signals
              got = []
              held = []
              return yield(got) unless Thread.current == Thread.main

              begin
                old = %i[INT TERM HUP].to_h { |s| [s, Signal.trap(s) { got << s; held << s }] }
                old.each { |s, h| Signal.trap(s, h) if h == 'IGNORE' }
                yield got
              ensure
                old&.each { |s, h| Signal.trap(s, h || 'DEFAULT') }
                again = held.find { |s| s != :INT } || held.first
                Process.kill(again, Process.pid) if again
              end
            end
          end
        end

        # Records the master bus to +path+ from the launch point (+at+;
        # right away by default) until #stop_recording, or for +frames+
        # frames when given (stopping by itself, sooner by #stop_recording;
        # PlaybackMethods' `rec_audio 8.bars`).  +output+ replaces
        # the file output (an object with #write and #close, e.g. for
        # specs).  While a take replays, nothing is written (render the
        # replay with -o instead), but the change is still made, so later
        # changes keep their recorded landing times.  Returns the Change;
        # #recordings lists the Recorders.
        def record_audio(path, at: nil, start_time: nil, overwrite: false, output: nil, frames: nil)
          point = at || LaunchPoint::NONE
          time = start_time && !point.given? ? start_time.to_r : launch_time(point, [], default: nil)
          data = { path: path.to_s }
          data[:frames] = frames if frames

          if Session.context&.replaying?
            return change(:record, :audio, time, data: data.merge(replay: true)) { |_t| }
          end

          raise IOError, 'Session is closed' if @closed
          ExitClose.register(self) # (here already for one that isn't realtime, or never runs)
          rec = Recorder.new(path.to_s, channels: @channels, sample_rate: output_open? ? sample_rate : 48000, output: output, overwrite: overwrite)
          @recording_lock.synchronize { @unwritten = @unwritten.reject(&:written?) << rec }
          change(:record, :audio, time, data: data) { |_t|
            start = @landing_frame || @frame
            rec.start(start)
            rec.stop(start + frames) if frames
            @recording_lock.synchronize { @recordings << rec }
          }
        end

        # The recordings of the master bus still running (Recorders).
        def recording_audio
          @recording_lock.synchronize { @recordings.reject(&:finished?) }
        end

        # Records +frames+ frames of the master bus into +output+ (an object
        # with #write and #close; see Sampler::AudioCapture) from the launch
        # point (+at+; right away by default), stopping by itself.  Not
        # listed in #recordings and not stopped by #stop_recording.
        # Returns the Change.
        def capture_audio(frames, output:, at: nil, start_time: nil)
          point = at || LaunchPoint::NONE
          time = start_time && !point.given? ? start_time.to_r : launch_time(point, [], default: nil)
          rec = Recorder.new('(capture)', channels: @channels, sample_rate: output_open? ? sample_rate : 48000, output: output)
          change(:capture_audio, :audio, time, data: { frames: frames }) { |_t|
            start = @landing_frame || @frame
            rec.start(start)
            rec.stop(start + frames)
            @recording_lock.synchronize { @captures << rec }
          }
        end

        # Stops every recording of the master bus at the launch point
        # (right away by default).  Returns the Change.
        def stop_recording(at: nil, start_time: nil)
          point = at || LaunchPoint::NONE
          time = start_time && !point.given? ? start_time.to_r : launch_time(point, [], default: nil)
          change(:stop_record, :audio, time, data: {}) { |_t|
            frame = @landing_frame || @frame
            @recording_lock.synchronize { @recordings.each { |r| r.stop(frame) } }
          }
        end

        # The recordings of the master bus (Recorders), oldest first.
        def recordings
          @recording_lock.synchronize { (@all_recordings + @recordings).uniq }
        end

        private

        def init_audio_recording
          @recording_lock = Mutex.new
          @recordings = []
          @all_recordings = []
          @captures = []
          @unwritten = [] # every Recorder of a file until it is written: waiting for its start, running, or stopped
        end

        # (no recorders: no Array a buffer)
        NONE = [].freeze

        # Gives the recorders the buffer of the mix that starts at session
        # frame +frame+ (called by #process_buffer after the output write).
        def record_mix(mix, frame)
          caps = @recording_lock.synchronize { @captures.empty? ? NONE : @captures.dup }
          unless caps.empty?
            done = caps.select { |r| r.write(mix, frame) }
            @recording_lock.synchronize { @captures -= done } unless done.empty?
          end

          list = @recording_lock.synchronize { @recordings.empty? ? NONE : @recordings.dup }
          return if list.empty?

          done = list.select { |r| r.write(mix, frame) }
          return if done.empty?

          @recording_lock.synchronize {
            @recordings -= done
            @all_recordings.concat(done)
            @all_recordings.shift while @all_recordings.length > 16
          }
          done.each do |r|
            @journal.note_entry(kind: :recorded, subject: :audio, lands: stamp(nil, frame: r.stop_frame), data: { path: r.path, seconds: r.seconds, peak: r.peak })
          end
        end

        # Finishes every recording (when the Session closes) and waits until
        # each is written (see Finish), those that stopped earlier too: the
        # program's exit ends their threads, and the rest of the file is lost.
        # A recording whose start never came leaves no file.
        def close_recordings
          recs = @recording_lock.synchronize {
            @all_recordings.concat(@recordings)
            list = @unwritten | @recordings | @captures
            @unwritten = []
            @recordings = []
            @captures = []
            list
          }
          Finish.wait(recs)
        end
      end
    end
  end
end

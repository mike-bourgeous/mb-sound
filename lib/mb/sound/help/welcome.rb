module MB
  module Sound
    module Help
      # The welcome screen's commands, grouped (ux-1 r3 item 1; maintainer:
      # "too condensed without visual affordances"): one command per line,
      # descriptions aligned and dim, through the same formatter as the
      # sheet's footer (Doc#commands).
      WELCOME = [
        ['Play', [
          ['bg :a, 220.hz.triangle.at(-20.db)', 'a sound in the background'],
          ['stop :a', 'stops it'],
          ['now', "what's playing and what you can do"],
        ]],
        ['Library', [
          ['find :bass', 'finds sounds by name or description'],
          ['audition L.inst.acid', 'plays one'],
          ['ruby L.inst.acid', 'its code, to change and make your own'],
        ]],
        ['Help', [
          ['lesson', 'guided lessons'],
          ['help', 'the one-screen sheet, with every topic'],
          ['help /reverb/', 'search names, topics, and docs'],
        ]],
      ].freeze

      # The most lines the welcome screen takes: 24 less the blank line and
      # the prompt after it.
      WELCOME_LINES = 22

      # The console's welcome screen (bin/sound.rb): the commands to start
      # with (WELCOME), a line set apart (the level check until there is a
      # level, then where to learn Ruby), then one random runnable tip
      # (maintainer, 2026-10-13: "A few more lines but yes").  It fits a
      # 24-line screen with the prompt under it (WELCOME_LINES), so tips
      # here are the short ones.  Plain under NO_COLOR or when +io+ isn't a
      # terminal.
      def self.welcome(random: Random.new, io: $stdout)
        t = Text
        doc = Doc.new
        trim = 20 * Math.log10([Session.monitor_gain, 1e-9].max)
        shown = Level.saved? && trim.abs >= 0.05 ? "  #{t.c(:dim, format('monitor trim %+.0f dB', trim))}" : ''
        doc.lines(["#{t.c(:title, 'Welcome to mb-sound,')} the interactive sound environment!#{shown}"])
        doc.commands(WELCOME)
        doc.lines([if Level.saved?
                     t.c(:dim, 'New to Ruby? https://www.ruby-lang.org/en/documentation/quickstart/')
                   else
                     "#{t.code('help.level')} #{t.c(:dim, 'sets a comfortable listening level (a monitor trim, not the renders)')}"
                   end])
        room = WELCOME_LINES - doc.to_s.lines.length - 1
        doc.lines([Desk.new(index).tip(random: random, lines: room).to_s])
        Help.for_output(doc.to_s, io)
      end

      # Runs the level check before the console's first prompt, the first
      # time only (maintainer, 2026-10-13: "Before starting Pry even?"):
      # when there is no saved level, +input+ is a terminal, and the output
      # is a real one (not OUTPUT_TYPE=null or ffmpeg).  Enter keeps the
      # default right away.  MB_SOUND_LEVEL_CHECK=0 skips it.  Returns the
      # chosen level, or nil if it didn't run or was cancelled.
      def self.first_level_check(input: $stdin, out: $stdout, output_type: MB::Sound::Internal.detect_output, player: nil)
        return nil if Level.saved? || ENV['MB_SOUND_LEVEL_CHECK'] == '0'
        return nil unless input.respond_to?(:tty?) && input.tty?
        return nil unless output_type == :device

        # The sound card first, so a missing one is one line instead of the
        # check's instructions and then an error (ux-fix-1 item 20)
        player ||= Level::SessionPlayer.new
        player.prepare if player.respond_to?(:prepare)
        out.puts Text.c(:dim, 'First launch: a quick level check (Enter keeps the default; help.level runs it again).')
        Level::Calibration.new(input: input, out: out, player: player).run
      rescue StandardError => e
        why = e.is_a?(DeviceOutput::Unavailable) ? e.message : "#{e.class}: #{e.message}"
        out.puts Text.c(:warn, "Level check skipped: #{why}; help.level runs it later")
        nil
      end
    end
  end
end

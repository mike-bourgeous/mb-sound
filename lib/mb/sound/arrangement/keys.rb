module MB
  module Sound
    class Arrangement
      # Which keyboard plays which track (the maintainer, 2026-12-21: "if I
      # type `design :bass` I expect the keyboard to play the bass,
      # regardless of what was armed before").  A keyboard is a Session MIDI
      # input, by its name (nil: the default input).  It plays the tracks
      # armed on it, until `design` lends it to the track being designed;
      # `design off` gives it back.  One keyboard follows; every other one
      # stays where it is, so an accompaniment played on a second keyboard
      # goes on.
      #
      # - #keys_of says what plays a track, from the arm states and what is
      #   lent; every move is that answer landed (OneSynth#aim).
      # - Lending never touches the arm states: `arm :lead` while designing
      #   arms it, and its keyboard gets there at `design off`.  A keyboard
      #   that isn't lent moves with `arm` at once, as ever.
      # - A track that doesn't play gets its synth before the keys move, and
      #   one that can't play them leaves them where they are.
      # - What is held down ends on the track where it began
      #   (Session::Hands).
      # - Undo never moves the keys.
      # - A take keeps which keyboard moved with the line that moved it
      #   (Take.note_choice); a `design` line without that note, one from
      #   before this, moves nothing when it replays.
      module Keys
        # What a move did (#design_keys, #keys_home), for the console's line.
        Moved = Data.define(:input, :to, :from, :note) do
          include MB::Sound::OneLinePrint

          def to_s
            return note if note
            who = Keys.keyboard_text(input)
            tracks = ->(list) { list.map(&:inspect).join(', ') }
            if to
              home = from - [to]
              "#{who} plays #{to.inspect} until design off#{" (then #{tracks.(home)} again)" unless home.empty?}"
            else
              from.empty? ? "#{who} plays no track now (arm :name, input: ... connects it)" : "#{who} plays #{tracks.(from)} again"
            end
          end

          def inspect = "#<#{self}>"
        end

        # The terminal UI's keyboard as an input of its own (#screen_keys).
        SCREEN = :onscreen

        # Keyboard +name+ for people.
        def self.keyboard_text(name)
          case name
          when nil then 'the keyboard'
          when SCREEN then 'the on-screen keyboard'
          else name.to_s
          end
        end

        NO_KEYS = {}.freeze

        # The keyboards lent to a track: { input name => track } (frozen).
        attr_reader :lent_keys

        # The same as last landed (frozen; the render thread reads it: a
        # keyboard's panel goes where its keys are, Controls::Layer).
        attr_reader :landed_keys

        # The names of the MIDI inputs that play track +name+ (nil: the
        # default one): the one it is armed on, unless that is lent, and
        # those lent to it.
        def keys_of(name)
          lent = lent_keys
          a = arms[name]
          home = a&.monitor && (a.wired? || !lent.key?(a.input)) ? [a.input] : []
          lent.empty? ? home : home | keys_on(name)
        end

        # The tracks keyboard +input+ plays (the one it is lent to, else
        # those armed on it).
        def key_tracks(input)
          lent = lent_keys
          lent.key?(input) ? [lent[input]] : home_tracks(input)
        end

        # The tracks armed on keyboard +input+.
        def home_tracks(input) = arms.select { |_, a| !a.wired? && a.input == input }.keys

        # True if a keyboard is armed on track +name+ to play it, wherever its
        # keys are now (a wire is no keyboard).
        def keyboard_on?(name) = (a = arms[name]) && a.monitor && !a.wired? && a.problem.nil? ? true : false

        # Gets track +name+, whose keys may have no synth to play (`stop :all`),
        # one for them, at +time+ (nil: now).  No undo step: it sounds with the
        # first key.
        def keys_ready(name, time = nil)
          tr = tracks[name]
          return if tr.nil? || !tr.patch? || keys_of(name).empty? || @session.playing_after_queue?(name)
          Session.with_context_fields(command: nil) { start_rest(tr, time) }
          sync_keys
        end

        # The keyboards lent to track +name+.
        def keys_on(name) = lent_keys.select { |_, t| t == name }.keys

        # The keyboard `design` moves unless it is told another: the one
        # armed first among those armed now, or following already (looked
        # up here only: a machine's own choice goes here).  Returns [name],
        # since the default input's name is nil, or nil when none is armed:
        # then nothing moves.
        def default_keyboard
          armed = arms.reject { |n, a| a.wired? || n == @screen_armed }.values.map(&:input)
          @mutex.synchronize {
            i = @keyboards.index { |k| armed.include?(k) || (@follows && @follows[0] == k && @lent_keys.key?(k)) }
            i && [@keyboards[i]]
          }
        end

        # The keyboard `keys:` names (as `arm`'s `input:` does: part of its
        # port's name): an input the session has, else +text+ itself, a
        # port to open.
        def keyboard_named(text)
          unless text.is_a?(String) || text.is_a?(Symbol)
            raise ArgumentError, "keys: names a keyboard, as arm's input: does (keys: 'nanoKEY'), or is false to leave the keys where they are (got #{text.inspect})"
          end
          inputs = @session.midi_inputs.reject { |n, _| n.nil? || n == SCREEN || Session::Name.wired(n) }
          want = text.to_s.strip.downcase
          raise ArgumentError, "keys: names a keyboard (keys: 'nanoKEY'); midi_ports lists them" if want.empty?
          name = inputs.keys.find { |n| n == text } || inputs.keys.find { |n| n.to_s.downcase == want }
          return name if name

          hits = inputs.select { |n, i| n.to_s.downcase.include?(want) || i.live_port_names.any? { |p| p.to_s.downcase.include?(want) } }.keys
          if hits.length > 1
            raise ArgumentError, "keys: #{text.inspect} is #{hits.map(&:inspect).join(' or ')}: say more of the name"
          end
          hits.first || text
        end

        # Lends a keyboard to track +name+ for `design`: the one named
        # +input+ ([name]; nil: #default_keyboard; false: none), any other
        # one design had moved going back.  Returns the Moved lines (none
        # when no keyboard is armed or the keys are there already).
        def design_keys(name, input = nil)
          return [] unless one_synth?
          replaying = Session.context&.replaying?
          if replaying
            choice = Take.replay_choice(:keys, name) or return []
            input = choice[0]
          else
            input = default_keyboard || false if input.nil?
            return [] if input == false && lent_keys.empty?
            Take.note_choice(:keys, name, [input])
          end

          out = (lent_keys.keys - [SCREEN]).reject { |k| input && k == input[0] }.map { |k| keys_home(k) }
          return out if input == false
          k = input[0]
          if lent_keys.key?(k) && lent_keys[k] == name
            restart_lent # (its synth was stopped: `stop :all`)
            return out
          end

          home = home_tracks(k)
          why = lend(k, name)
          return out << Moved.new(input: k, to: nil, from: [], note: "#{Keys.keyboard_text(k)} stays where it is: #{why}") if why
          @mutex.synchronize {
            @keyboards << k unless @keyboards.include?(k)
            @follows = [k]
          }
          out << Moved.new(input: k, to: name, from: home, note: nil)
        end

        # Gives keyboard +input+ back to the tracks armed on it, or without
        # one every keyboard that `design` moved.  Returns the Moved (an
        # Array of them without +input+; nil for a keyboard that isn't lent).
        def keys_home(*input)
          return (lent_keys.keys - [SCREEN]).map { |k| keys_home(k) } if input.empty?

          k = input[0]
          return nil unless lent_keys.key?(k)
          was = lent_keys[k]
          home = home_tracks(k)
          @mutex.synchronize { @lent_keys = @lent_keys.except(k).freeze }
          move_keys([*home, was], k)
          Moved.new(input: k, to: nil, from: home, note: nil)
        end

        # The on-screen keyboard as a keyboard of its own on track +name+
        # (nil: ends that), for when the default input, which it plays into,
        # plays another track (UI::Keyboard::Takeover): what is designed is
        # what it plays.
        def screen_keys(name)
          return keys_home(SCREEN) if name.nil?
          return if lent_keys[SCREEN] == name
          why = lend(SCREEN, name) or return nil
          MB::Sound.live_error(ArgumentError.new("the on-screen keyboard can't play #{name.inspect}: #{why}"))
        end

        # The track KEYS armed by itself (UI::Keyboard::Takeover), so that
        # arm doesn't count as the player's own keyboard.
        attr_writer :screen_armed

        # The tracks `rec` and `capture` without names record into: those
        # armed whose keyboard is there, else the ones the lent keys play
        # (and the one the on-screen keyboard was given, as when it arms
        # one).
        def record_names
          lent = lent_keys
          names = arms.reject { |n, a| keys_away?(n, a) }.keys
          names = lent.values.uniq if names.empty?
          lent.key?(SCREEN) ? names | [lent[SCREEN]] : names
        end

        # The armed tracks whose keyboard is lent to another track.
        def away_names = arms.select { |n, a| keys_away?(n, a) }.keys

        # What track +name+ is recorded from: input +input+ if given; what
        # the track hears, where `design` moved its keyboard or gave it one
        # (Session::Hands); else, and for one no keys play, the input it is
        # armed on.  +past+ (`capture`): what it heard, also where its keys have
        # left it since.
        def recorded_input(name, input = nil, past: false)
          return @session.midi_in(input) if input
          arm = arms[name]
          moved = @mutex.synchronize { @moved_keys.dup }
          if moved.value?(name) || (arm && !arm.wired? && moved.key?(arm.input))
            h = @session.hands(name)
            return h if keys_of(name).empty? ? past && h.note_positions.any? { |_, type| type == :note_on } : true
          end
          @session.midi_in(arm&.input)
        end

        # "KRONOS>bass" for each keyboard design moved (UI.prompt_status and
        # the status row).
        def keys_status = lent_keys.filter_map { |k, t| "#{k.nil? ? 'keys' : k}>#{t}" unless k == SCREEN }

        # What `tracks` says of track +name+'s keys, or nil.
        def keys_note(name)
          on = keys_on(name)
          return "played by #{on.map { |k| Keys.keyboard_text(k) }.join(' and ')}" unless on.empty?
          a = arms[name]
          "#{Keys.keyboard_text(a.input)} is on #{lent_keys[a.input].inspect} until design off" if a && keys_away?(name, a)
        end

        # Notes keyboard +input+ was armed (#arm; #default_keyboard's order).
        def keyboard_armed(input)
          @mutex.synchronize { @keyboards << input unless @keyboards.include?(input) }
        end

        # Lets go of every lent keyboard (#panic_disarm, a cleared set).
        def drop_keys
          lent_keys.each_key { |k| keys_home(k) }
          @mutex.synchronize { @keyboards.clear; @follows = nil }
        end

        # After an undo or redo, which never moves lent keys: a track they play
        # has a synth for them, and one that only waited for keys which have left
        # it goes.
        def keys_after_undo
          restart_lent
          return if !one_synth? || changed_nothing? # (an older take: it played on, silent)
          tracks.each_key { |n| Session.with_context_fields(command: nil) { leave_rest(n, @session.now) } if keys_of(n).empty? }
        end

        # Gets each track with lent keys a synth for them if an undo or a stop
        # took it, from where that lands.
        def restart_lent
          lent_keys.each_value.to_a.uniq.each { |n|
            keys_ready(n, @session.last_queued(n)&.time)
          }
        end

        private

        def init_keys
          @lent_keys = NO_KEYS
          @landed_keys = NO_KEYS
          @keyboards = [] # (input names, in the order first armed)
          @follows = nil # ([the input design moved last])
          @screen_armed = nil
          @moved_keys = {} # ({ input name => the track it was lent to last })
        end

        # True if armed track +name+'s keyboard (+arm+'s) is on another track.
        def keys_away?(name, arm)
          lent = lent_keys
          !lent.empty? && !arm.wired? && lent.key?(arm.input) && lent[arm.input] != name
        end

        # Lends keyboard +input+ to track +name+.  Returns why it can't be, or
        # nil.
        def lend(input, name)
          tr = tracks[name] or return "there is no track #{name.inspect}"
          return "#{name.inspect} plays a graph, which takes no notes" unless tr.patch?
          why = synth_for_keys(tr)
          return "#{name.inspect} can't play them (#{why})" if why

          was = lent_keys[input]
          @mutex.synchronize {
            @lent_keys = @lent_keys.merge(input => name).freeze
            @moved_keys[input] = name
          }
          move_keys([name, *home_tracks(input), was].compact, input)
          nil
        end

        # Gets track +tr+ a synth the keys can play, unless it has one that a
        # clip's end hasn't ended (OneSynth#rings_on?).
        # Returns why it can't, or nil.
        def synth_for_keys(tr)
          return start_rest(tr) unless @session.playing_after_queue?(tr.name) && @session.hands?(tr.name)&.ports? && !rings_on?(tr.name)
        end

        # Lands what #keys_of says now for tracks +names+ (the first is where
        # keyboard +input+ goes), outside the undo steps, together with the
        # start of a synth still warming up: until then the keys play where
        # they were.  A track the keys leave without a clip rings out.
        def move_keys(names, input)
          Session.with_context_fields(command: nil) {
            to = lent_keys[input]
            names = names.uniq.select { |n| tracks[n] || @session.hands?(n) }
            names.each { |n|
              next if keys_of(n).empty? || !tracks[n]&.patch?
              why = synth_for_keys(tracks[n])
              if why then arm_event(n, :arm_silent, input: arms[n].input, problem: why) if arms[n]
              else prepare_keys(@session.timeline_nodes_of(n))
              end
            }
            start = names.filter_map { |n| @session.queued_start(n) unless keys_of(n).empty? }.max_by(&:seq)
            names.each { |n|
              aim(n, :keys, @session.now, { input: input, to: to }.compact, follows: start) { keys_landed(input, to) }
              leave_rest(n, @session.now)
            }
          }
          sync_keys
        end

        # A move landed (render lock held): the panel of the keyboard goes
        # with it.
        def keys_landed(input, name)
          landed = landed_keys.dup
          name ? landed[input] = name : landed.delete(input)
          @landed_keys = landed.freeze
          @session.controls.look_again
        end

        # Keyboards lent to a track that is gone (an undo) go back (#sync_keys).
        def keys_without_track
          known = tracks
          lent_keys.each_value.to_a.uniq.each { |t| keys_leave(t) unless known.key?(t) }
        end

        # Track +name+ goes: keyboards lent to it go back.
        def keys_leave(name)
          keys_on(name).each { |k|
            m = keys_home(k)
            Internal.console_puts("\e[2m#{name.inspect} is gone: #{m}\e[0m") if m && k != SCREEN && !Session.context&.replaying?
          }
        end
      end

      include Keys
    end
  end
end

# A model of tracks whose clip and keys share one synth (Arrangement::
# OneSynth), and random sessions to compare it with: what each track plays, as
# the sum of its notes' numbers, worked out note by note from the lines typed
# and the keys played.
#
# Three tracks, each heard alone on its own channel: :a plays chords, :b is a
# one-voice bass, :c has no clip at first.  Clips play quarter notes half a
# step long, so lines that start or change a graph run in their gaps; arming,
# holds, stops, and keys come anywhere.
#
# With `routes: true` the lines also send the tracks to a bus and back (`feed`,
# `turn`, `mute`, `unmute`, `unwire` on a send), and the bus plays the sum of
# what it gets on the fourth channel: whatever the keys, clips, and undo do to a
# track, the bus has it at the level of its send (.tap_differs).
module ClipAndHands
  STEP = 24_000
  LINES = {
    a: 'seq(36, 40, 43, 35).n4.legato(0.5).loop',
    b: 'seq(24, 28, 31, 23).n4.legato(0.5).loop',
    c: 'seq(48, 52, 55, 47).n4.legato(0.5).loop',
  }.freeze
  NOTES = { a: [36, 40, 43, 35], b: [24, 28, 31, 23], c: [48, 52, 55, 47] }.freeze
  SETUP = [
    'quant :now',
    'track(:a) { |c| s = c.synth(voices: 14) { |v| v.number * v.gate }; channels(s, 0.constant, 0.constant) }',
    'track(:b) { |c| s = c.synth(voices: 1) { |v| v.number * v.gate }; channels(0.constant, s, 0.constant) }',
    'track(:c) { |c| s = c.synth(voices: 14) { |v| v.number * v.gate }; channels(0.constant, 0.constant, s) }',
    'bg :z, 0.constant, on: :now',
    "bg :a, #{LINES[:a]}, on: :now",
    "bg :b, #{LINES[:b]}, on: :now",
  ].freeze

  # The tracks of SETUP on four channels, and the bus they are sent to.
  ROUTES_SETUP = SETUP.map { |l| l.sub(/channels\((.*)\) \}/, 'channels(\\1, 0.constant) }') }
    .insert(1, 'bus(:tap) { |b| l, c, r, _ = b.outputs; channels(0.constant, 0.constant, 0.constant, l + c + r) }').freeze

  # Lines about track +t+'s send, with a level drawn by +rng+.
  def self.route_lines(t, rng)
    send = ":\"#{t}>tap\""
    ["feed :#{t}, :tap, #{[0.25, 0.5, 1.0].sample(random: rng)}", "turn #{send}, #{[0.125, 0.75].sample(random: rng)}", "mute #{send}", "unmute #{send}", "unwire #{send}"]
  end

  # (+rev+ counts the `fx` lines of the track, +gain+ is the last one's)
  Track = Struct.new(:name, :armed, :clip_on, :held, :gain, :rev, :playing, keyword_init: true)

  # One random session: its keys and lines, by +rng+, for +blocks+ blocks of
  # 800 frames.
  class Walk
    attr_reader :events, :lines, :blocks

    def initialize(rng, blocks: 240, routes: false)
      @rng = rng
      @routes = routes
      @blocks = blocks
      @events = [] # [frame, :on/:off/:pedal, note or down?]
      make_keys
      make_lines
    end

    def frames = @blocks * 800

    # The keyboard's MIDI::Stream.
    def stream
      ev = MB::Sound::MIDI::Event
      list = @events.map { |f, kind, x|
        bytes = case kind
                when :on then [0x90, x, 100]
                when :off then [0x80, x, 64]
                else [0xB0, 64, x ? 127 : 0]
                end
        ev.parse(bytes, time: Rational(f, 48_000))
      }
      MB::Sound::MIDI::Stream.new(MIDIListSource.new(*list))
    end

    # What each track plays ([track][frame], Arrays of numbers), and the frames
    # to leave out (a graph that comes back or goes fades over 5 ms).
    def expected
      Model.new(self).run
    end

    # The session's output for the lines, in buffers of +sizes+ (of 800
    # frames in all): [track][frame].
    def play(session, sizes: [800], binding: MB::Sound::Take.console_binding, take: nil)
      session.midi_in.input = stream
      out = Array.new(@routes ? 4 : 3) { [] }
      run = ->(code) {
        MB::Sound::Session.with_context(session: session) { take ? take.line(code, binding) : binding.eval(code) }
      }
      (@routes ? ROUTES_SETUP : SETUP).each(&run)
      steps = session.undo_steps.length
      @blocks.times do |i|
        @lines[i]&.reject! { |c| (at = c[/"(\w>tap)"/, 1]) && !route_line?(session, c, at) }
        (@lines[i] || []).each { |c|
          # (nothing to undo, or to stop but a tail: no step the model counts)
          next if c.start_with?('undo') && session.undo_steps.length <= steps
          next if c.start_with?('stop') && !session.playing_after_queue?(c[/:(\w)/, 1].to_sym)
          run.(c)
          (@routed ||= []) << (i * 800) if @routes
        }
        sizes.each { |n| session.process_buffer(n).first(out.length).each_with_index { |c, k| out[k].concat(c.to_a) } }
        yield i if block_given?
      end
      out
    end

    # The frames where a line was run, for .tap_differs.
    def routed = @routed || []

    private

    # Whether line +code+ about the send +at+ does something now, a step to undo.
    def route_line?(session, code, at)
      return false unless session.send_names.include?(at.to_sym)
      muted = session.send_names(muted: true).include?(at.to_sym)
      case code
      when /\Amute/ then !muted
      when /\Aunmute/ then muted
      else true
      end
    end

    def make_keys
      f = 1000
      pedal = false
      down = {}
      while f < frames - 30_000
        f += @rng.rand(200..9000)
        case @rng.rand(10)
        when 0..5
          n = @rng.rand(60..71)
          next if down[n] && down[n] > f
          len = @rng.rand(500..40_000)
          down[n] = f + len
          @events << [f, :on, n] << [f + len, :off, n]
        when 6
          pedal = !pedal
          @events << [f, :pedal, pedal]
        end
      end
      @events << [f + 41_000, :pedal, false] if pedal
      @events.sort_by!.with_index { |(t, kind, _), i| [t, kind == :off ? 0 : 1, i] }
    end

    def make_lines
      @lines = {}
      steps = 0
      (4...@blocks - 40).each do |i|
        next unless @rng.rand(9) == 0
        gap = (i * 800) % STEP >= STEP / 2 && ((i + 1) * 800) % STEP >= STEP / 2
        t = %i[a b c].sample(random: @rng)
        choices = ["arm #{t.inspect}", "disarm #{t.inspect}", "hold #{t.inspect}", "unhold #{t.inspect}", "stop #{t.inspect}, fade: 0"]
        choices += ["bg #{t.inspect}, #{LINES[t]}, on: :now", "fx #{t.inspect}, ->(s) { s * #{@rng.rand(1..3)} }, on: :now", 'undo on: :now'] * 2 if gap
        choices += ClipAndHands.route_lines(t, @rng) * 2 if @routes
        choices.reject! { |c| c.start_with?('undo') } if steps == 0
        c = choices.sample(random: @rng)
        steps += c.start_with?('undo') ? -1 : 1
        (@lines[i] ||= []) << c
      end
    end
  end

  # Works out what a Walk plays.
  class Model
    def initialize(walk)
      @walk = walk
      @tracks = {
        a: Track.new(name: :a, armed: false, clip_on: true, held: false, gain: 1, rev: 0, playing: true),
        b: Track.new(name: :b, armed: false, clip_on: true, held: false, gain: 1, rev: 0, playing: true),
        c: Track.new(name: :c, armed: false, clip_on: false, held: false, gain: 1, rev: 0, playing: false),
      }
      @keys = { a: [], b: [], c: [] } # [note, down?]
      @owned = { a: {}, b: {}, c: {} } # (the keys down that began on the track)
      @left = { a: [], b: [], c: [] } # (those of a synth ringing out under a new one)
      # (the synth there: the revision it was built from, and its gain)
      @synth = { a: [0, 1], b: [0, 1], c: [0, 1] }
      @revs = 0
      @left_gain = { a: 1, b: 1, c: 1 }
      @pedal = { a: false, b: false, c: false }
      @pedal_down = false
      @sounding = { a: nil, b: nil, c: nil }
      @undo = []
      @masks = { a: [], b: [], c: [] }
    end

    def run
      marks = {}
      @walk.lines.each { |i, list| (marks[i * 800] ||= []).concat(list.map { |l| [0, l] }) }
      (0..@walk.frames / (STEP / 2)).each { |k| (marks[k * STEP / 2] ||= []) << [k.even? ? 3 : 1, nil] }
      @walk.events.each { |f, kind, x| (marks[f] ||= []) << [2, [kind, x]] }
      out = { a: [], b: [], c: [] }
      at = 0
      marks.keys.sort.each do |f|
        break if f > @walk.frames
        out.each { |t, list| list.concat([value(t)] * (f - at)) }
        at = f
        marks[f].sort_by.with_index { |(o, _), i| [o, i] }.each { |o, x|
          case o
          when 0 then line(x, f)
          when 1 then @sounding.each_key { |t| @sounding[t] = nil }
          when 2 then key(*x)
          when 3 then clip_step(f)
          end
        }
      end
      out.each { |t, list| list.concat([value(t)] * (@walk.frames - at)) }
      [out.values, @masks.values]
    end

    private

    def value(t)
      sum = ->(hands, clip) { t == :b ? hands.last || clip : hands.sum + clip }
      @synth[t][1] * sum.(@keys[t].map(&:first), @sounding[t] || 0) + sum.(@left[t].map(&:first), 0) * @left_gain[t]
    end

    def clip_step(f)
      @tracks.each { |t, tr|
        next unless tr.playing && tr.clip_on && !tr.held && !(t == :b && !@keys[t].empty?)
        @sounding[t] = NOTES[t][f / STEP % 4]
      }
    end

    def key(kind, x)
      case kind
      when :on
        @tracks.each { |t, tr|
          next unless tr.armed
          @keys[t].reject! { |n, _| n == x }
          @left[t].reject! { |n, _| n == x } # (struck again: the older one ends)
          @keys[t] << [x, true]
          @owned[t][x] = true
          @sounding[t] = nil if t == :b
        }
      when :off
        @owned.each_value { |o| o.delete(x) }
        [@keys, @left].each { |all|
          all.each { |t, list|
            k = list.find { |n, down| n == x && down } or next
            @pedal[t] ? k[1] = false : list.delete(k)
          }
        }
      when :pedal
        @pedal_down = x
        @tracks.each { |t, tr|
          if x then @pedal[t] = true if tr.armed
          else
            @pedal[t] = false
            @keys[t].select!(&:last)
            @left[t].select!(&:last)
          end
        }
      end
    end

    # (a held track no keys play is muted whole, over 5 ms)
    def line(code, f)
      was = @tracks.transform_values { |tr| [tr.held, tr.armed] }
      change(code, f)
      @tracks.each { |t, tr| @masks[t] << (f...f + 300) if was[t] != [tr.held, tr.armed] && (tr.held || was[t][0]) }
    end

    def change(code, f)
      if code.start_with?('undo')
        t, kind, was, had = @undo.pop
        return if t.nil? || kind == :route
        tr = @tracks[t]
        new_gain = was.gain != tr.gain
        @pedal[t] = true if was.armed && !tr.armed && @pedal_down
        gone = tr.playing && !was.playing
        @tracks[t] = was
        # (a graph that comes back plays on with the keys it had that are
        # still down)
        if (kind == :fx && tr.playing) || (kind == :stop && !tr.playing)
          @keys[t] = had.select { |n, _| @owned[t][n] }.map { |n, _| [n, true] }
        end
        @synth[t] = [was.rev, was.gain] if kind == :fx && tr.playing
        @sounding[t] = nil if gone
        @masks[t] << (f..) if was.held && !was.armed && !@keys[t].empty? # (as under bg)
        @masks[t] << (f...f + 300) if new_gain || gone || kind == :bg || kind == :fx || kind == :stop
        return
      end

      # (it changes nothing of what the track plays)
      return @undo << [nil, :route] if code.include?('>tap') || code.start_with?('feed')

      word, t = code.match(/\A(\w+) :(\w)/).captures
      t = t.to_sym
      tr = @tracks[t]
      was = tr.dup
      had = @keys[t].select(&:last).map(&:dup) # (those on the pedal alone end)
      case word
      when 'arm'
        return if tr.armed
        tr.armed = true
        @owned[t].clear if !tr.playing && @keys[t].empty? && @left[t].empty?
        new_synth(t, f) if !tr.playing && @synth[t][0] != tr.rev
        tr.playing = true
        @pedal[t] = true if @pedal_down
      when 'disarm'
        tr.armed = false
        tr.playing = false unless tr.clip_on
      when 'hold'
        tr.held = true
        @sounding[t] = nil
      when 'unhold'
        tr.held = false
      when 'stop'
        return unless tr.playing
        if tr.armed
          return if !tr.clip_on
          tr.clip_on = false
        else
          tr.playing = tr.clip_on = false
          @keys[t].clear
          @left[t].clear
          @masks[t] << (f...f + 300)
        end
        @sounding[t] = nil
      when 'bg'
        fresh = !tr.playing
        # (a held track may be built again for a clip, without the keys it
        # no longer hears: not followed from there on)
        @masks[t] << (f..) if tr.held && !tr.armed && !@keys[t].empty?
        tr.clip_on = tr.playing = true
        if fresh
          new_synth(t, f)
        end
      when 'fx'
        gain = code[/s \* (\d)/, 1].to_i
        tr.gain = gain
        tr.rev = @revs += 1
        if tr.playing
          @synth[t] = [tr.rev, gain]
          @masks[t] << (f...f + 300)
        end
        word = 'fx'
      end
      @undo << [t, word.to_sym, was, had]
    end

    # Track +t+ starts a new synth at frame +f+, over the one whose last keys
    # ring out.
    def new_synth(t, f)
      tr = @tracks[t]
      @left[t].concat(@keys[t])
      @left_gain[t] = @synth[t][1]
      @keys[t].clear
      @synth[t] = [tr.rev, tr.gain]
      @masks[t] << (f...f + 300)
    end
  end

  # Where the bus doesn't have what the tracks play (+out+) at the levels of
  # their sends, +levels+ after each buffer of 800 frames ([{ track => level }]),
  # or nil.  The glides after a line are left out.
  def self.tap_differs(walk, out, levels)
    skip = walk.routed.to_h { |f| [f / 800, true] }
    levels.each_with_index do |list, i|
      next if skip[i]
      (i * 800...(i + 1) * 800).each do |f|
        want = %i[a b c].each_with_index.sum { |t, k| out[k][f] * list.fetch(t, 0) }
        next if (out[3][f] - want).abs < 1e-3
        return "the bus at frame #{f}: played #{out[3][f]}, should be #{want} (sends #{list}); lines #{walk.lines.select { |b, _| b <= i }.inspect}"
      end
    end
    nil
  end

  # The levels of the sends of +session+'s tracks to the bus.
  def self.send_levels(session)
    (session.send_names - session.send_names(muted: true)).to_h { |n| [n[0].to_sym, session.knob_named(n).value] }
  end

  # The first frame of track +k+ where +out+ isn't what +walk+ expects, with
  # what both play there, or nil.
  def self.differ(walk, out)
    want, masks = walk.expected
    want.each_with_index do |list, k|
      bad = list.each_index.find { |i| list[i] != out[k][i] && masks[k].none? { |m| m.cover?(i) } } or next
      return "track #{%i[a b c][k].inspect} at frame #{bad}: played #{out[k][bad]}, should be #{list[bad]}; lines #{walk.lines.select { |i, _| i * 800 <= bad }.inspect}; keys #{walk.events.select { |f, *| f <= bad && f > bad - 60_000 }.inspect}"
    end
    nil
  end
end

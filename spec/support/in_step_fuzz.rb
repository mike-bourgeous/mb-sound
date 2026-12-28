# In-step fuzz: random lines (seeks, stops, lines typed again, mutes, pauses, undo)
# about tracks that all read one stereo sound, asked after every buffer
# (spec/lib/mb/sound/session/channels_in_step_spec.rb):
#
# - has the sound made no more frames than were played (two readers of one graph have
#   it run too fast)
# - is every started player's graph where the sound is, whether it is heard or not
#
#   FUZZ=100 bundle exec rspec spec/lib/mb/sound/session/channels_in_step_spec.rb
module InStepFuzz
  SOURCE = '$y = (100.7.hz.sine * 0.1 + 0.05.hz.ramp * 0.5 + 0.5).proc { |d| InStepFuzz.count(d) }.pan(0.0)'.freeze
  NAMES = %w[:a :b :c].freeze
  SIZES = [128, 256, 367, 512, 800].freeze

  # What a track plays.
  SOUNDS = [
    'channels(0.constant, $y.right)', 'channels($y.left,0.constant)', 'channels($y.left*0.5,$y.right*0.5)', '$y.width(0.5)',
    'seq(C3,rest,rest,E3).n8.loop.synth(voices:2){|v| v.hz.sine*v.amp_env(0.001,0.05,0.3,0.1)*$y.right}', '$y.compress',
    'seq(C3,E3).n4.loop.synth(voices:1){|v| v.hz.sine*v.amp_env(0.001,0.05,0.3,0.1)*$y.left}',
  ].freeze

  class << self
    # The frames the shared sound has made.
    attr_accessor :made

    def count(data)
      self.made += data.length
      data
    end
  end

  module_function

  # A line to type.  (Every choice is drawn whatever the line: a seed keeps its
  # history as long as these stay in their order.)
  def line(g)
    n = NAMES[g.rand(3)]
    w = [', on: :now', ', on: 1.beat', ', on: 1.bar', ''][g.rand(4)]
    [
      "seek #{(1 + g.rand * 4).round(3)}", 'seek 0', 'rewind', "bpm #{60 + g.rand(140)}", "stop #{n}#{w}", "resume #{n}#{w}",
      "track #{n}, #{SOUNDS[g.rand(SOUNDS.length)]}#{w}", "track #{n}, #{SOUNDS[g.rand(SOUNDS.length)]}#{w}",
      "mute #{n}", "unmute #{n}", "solo #{n}", 'unsolo', 'pause', 'unpause', 'undo', 'redo!', "fadeout #{n}, #{(g.rand * 0.3).round(3)}", "untrack #{n}",
      "accel #{80 + g.rand(80)}, over: 1.bar", "at_bar(#{(1 + g.rand * 4).round(2)}){ seek #{(1 + g.rand * 3).round(2)} }", "level #{n}, 0.5",
    ][g.rand(21)]
  end

  # What is wrong first in history +seed+ (a String), or nil.
  def run(seed)
    g = Random.new(seed)
    size = SIZES[seed % 5]
    self.made = 0
    MB::Sound.seed(1)
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 120), raise_errors: true)
    typed = []
    type = ->(l) {
      out, err = $stdout, $stderr
      $stdout = $stderr = StringIO.new
      begin
        typed << l
        MB::Sound::Session.with_context(session: s) { MB::Sound::Take.console_binding.eval(l) }
      rescue ArgumentError, RuntimeError, NoMethodError => e # (nothing to stop, to undo, ...)
        typed[-1] = "#{l}  # #{e.class}"
      ensure
        $stdout, $stderr = out, err
      end
    }
    [SOURCE, 'track :base, channels($y.left*1e-3,0.constant), on: :now'].each(&type)
    sides = MB::Sound::Take.console_binding.eval('$y').outputs

    40.times do
      (1 + g.rand(3)).times { type.(line(g)) }
      (1 + g.rand(60)).times do
        count = g.rand(12) == 0 ? 1 + g.rand(3000) : size
        before = made
        s.process_buffer(count)
        bad = behind(s, sides)
        bad << "the sound made #{made - before} frames of #{count}" if made - before > count
        return "seed #{seed}, #{size} frames: #{bad.first(3).join(', ')}, after\n  #{typed.last(8).join("\n  ")}" unless bad.empty?
      end
    end
    nil
  rescue StandardError => e
    "seed #{seed}, #{size} frames: #{e.class}: #{e.message.lines.first.to_s.chomp}, after\n  #{typed.last(8).join("\n  ")}"
  ensure
    s&.close
    MB::Sound.rewind
  end

  # Which started players' readers of +sides+ (the sound's channels) aren't where it is.
  def behind(session, sides)
    frames = MB::Sound::GraphNode::ChannelFrames.of(sides[0])
    session.instance_variable_get(:@players).each_value.select(&:started).flat_map { |p|
      p.input.graph(include_tees: true).filter_map { |n|
        next unless n.is_a?(MB::Sound::GraphNode::Tee::Branch) && n.reader && (i = sides.index { |o| o.equal?(n.owner_tee.sources[:input]) })

        lag = n.unread + frames.waiting(i)
        "#{p.name} is #{lag} frames behind on side #{i + 1}" if lag != 0
      }
    }.uniq
  end
end

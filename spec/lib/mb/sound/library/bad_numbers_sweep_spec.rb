require_relative '../../../../support/library_ends'

# No library sound makes a NaN or an infinity, whatever its knobs are turned
# to: a block with one is silence (Session::BadNumbers).  Train 157: a clip
# from 250 to 5000 turned below 0 under a root (dub_chord), and a brightness
# past 1 leaving its other share below 0 (the plucks).
#
# Each instrument, kit, effect, and master plays as it comes, with every knob
# at one place of its range (its ends, and 0.37), and with some knobs there
# alone.  Every suite runs the sounds that were wrong; the slow tier a sample
# of all of them, 12 knobs each, and rake spec:sweeps all, 20 knobs each
# (SweepSample; every knob of all took two hours of CPU, once, and only the
# plucks' was wrong).
RSpec.describe('library sounds make no bad numbers, wherever their knobs are', :aggregate_failures) do
  bad_quick = %i[dub_chord overtone_drone overtone_dance rain_chord nylon_pluck].freeze
  # (a master that needs a track to match)
  left_out = %w[L.master.match].freeze
  entries = MB::Sound::Library.index.entries
    .select { |e| %i[instrument kit effect master].include?(e.kind) && e.shelf.shipped? && !left_out.include?(e.head_path) }
    .reject { |e| e.family == :sq80 || e.name.to_s.start_with?('sq80') } # (the SQ-80 patches stay out of sweeps for now)
    .uniq(&:head_path).sort_by(&:head_path)

  before { @console, $stdout = $stdout, StringIO.new } # (a turn says what it did)

  after do
    $stdout = @console
    @session&.close
    MB::Sound.rewind
  end

  def play(entry)
    MB::Sound.rewind
    MB::Sound.seed(1)
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2)
    @bad = 0
    allow(@session).to receive(:note_bad_numbers) { @bad += 1 }
    sound = %i[instrument kit].include?(entry.kind)
    riff = sound ? LibraryEnds.riff(entry) : LibraryEnds::RIFF.call
    within {
      if sound then MB::Sound.track(:x, riff, entry)
      else MB::Sound.track(:x, riff) { |c| entry.call(MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.05, 0.6, 0.05) }.stereo) }
      end
      MB::Sound.bg(:x, riff)
    }
  end

  def within(&) = MB::Sound::Session.with_context(session: @session, &)

  # Turns knob +k+ to +at+ (0..1) of its range (an end worked out along a curve
  # can be a hair past it).
  def turn(k, at) = set(k, k.spec.clamp(k.spec.value(at)))

  # Turns knob +k+ to +v+, in whole notes where the code gave a tempo length.
  def set(k, v)
    within { @session.turn(k.name, v, smooth: 0) }
  rescue MB::Sound::Param::Error => e
    raise unless e.message.include?('is a tempo length')
    within { @session.turn(k.name, MB::Sound::Sequence::Duration.new([v.to_f, 0.01].max.rationalize(0.001)), smooth: 0) }
  end

  # How many of the next +blocks+ held a bad number.
  def bad(blocks)
    @bad = 0
    blocks.times { @session.process_buffer }
    @bad
  end

  SweepSample.rows(entries, daily: 0, full: 25) do |entry, i, tier|
    tier = { swept: true } if bad_quick.include?(entry.name)
    it entry.head_path, **tier, render_budget: { seconds: 900, reason: 'each knob of a sound at three places' } do
      play(entry)
      expect(bad(30)).to eq(0), "#{entry.head_path} makes bad numbers as it comes"
      knobs = @session.knobs.select { |n, _| n.to_s.start_with?('x/') }.values
      code = knobs.to_h { |k| [k, k.latest_value] }
      some = SweepSample::WHOLE ? 20 : 12
      some = 0 if bad_quick.include?(entry.name) && !SPEC_SLOW && !SweepSample::WHOLE
      knobs.sample(some, random: Random.new(SweepSample::SEED * 1000 + i)).each do |k|
        [0.0, 1.0, 0.37].each do |at|
          turn(k, at)
          expect(bad(16)).to eq(0), "#{entry.head_path}: #{k.name} at #{at} of its range"
        end
        set(k, code[k])
        bad(2)
      end
      # (the plucks' brightness, wrong alone)
      knobs.grep(->(k) { k.name.to_s.end_with?('aease/out_high') }).each { |k| turn(k, 0.0); expect(bad(16)).to eq(0), k.name.to_s; turn(k, 0.75); bad(2) } if bad_quick.include?(entry.name)
      [0.37, 0.0, 1.0].each do |at|
        knobs.each { |k| turn(k, at) }
        expect(bad(16)).to eq(0), "#{entry.head_path}: every knob at #{at} of its range"
      end
    end
  end
end

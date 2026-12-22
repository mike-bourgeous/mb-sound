# The shared settings every example starts from: tuning, the default
# transport (position, tempo, meter, key), the default Session's master
# gain, the random seed, and note smoothing.  spec_helper resets them before
# each example and before each top-level group's before(:all) hooks, so a
# render made once for a whole file starts from them too: an example that
# left `tuning a4: 432` (pitch_spec) once made render_window_spec's
# before(:all) song render at A4 = 432 Hz, and its sections, rendered in
# examples at 440 Hz, differed from it (batch55-fixes-1, seed 46309).
module ExampleDefaults
  # Puts the shared settings back to their defaults.
  def self.reset
    MB::Sound::Tuning.default.reset
    # The default transport starts every example at 0, 120 BPM, 4/4: a
    # Session made without its own transport moves it, and an example that
    # forgot `MB::Sound.rewind` (or loaded a set's `bpm 126`) shifted every
    # later example in its process (ux-r3-session, 2026-10-17: a drum
    # machine a sample late, a spy's stamps 14 buffers late).
    t = MB::Sound::Sequence.transport
    t.seek(0) unless t.position.zero?
    t.reset_tempo(120) unless t.bpm == 120 && t.tempo_map.static? # (a ramp left from bar 9 would have stayed)
    t.meter(1, at: 0) unless t.meters.length == 1 && t.bar_length(0) == 1
    t.reset_key unless t.keys.length == 1 && t.key == MB::Sound::MusicalKey.default
    MB::Sound::Session.default.master_gain = MB::Sound::Session::DEFAULT_MASTER_GAIN
    MB::Sound::Session.default.master_gain_post = false
    MB::Sound.seed(MB::Sound::Internal.default_seed) # random phases etc. don't depend on example order
    MB::Sound::Notes.control_smoothing = MB::Sound::Notes::CONTROL_SMOOTHING
    MB::Sound::Notes.bend_smoothing = MB::Sound::Notes::BEND_SMOOTHING
    # (every track's inner numbers are cells; an example tagged
    # `every_track: false` runs with M1b's rule, the switch back: the
    # specs of binding a node's number, which a cell makes needless)
    MB::Sound::Session::Containers.every_track = true
  end
end

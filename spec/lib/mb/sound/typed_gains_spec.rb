# Every word that takes a gain reads a bare negative number by one rule
# (Decibels.gain_of): `master_gain -6` is a slip for -6.db, read so at the
# prompt with a warning and refused in a script.  (master_gain, stem_gain:,
# and a sampler region's gain: multiplied by -6, 16 dB louder and upside
# down; the others refused it at the prompt too; 2026-12-25.)
RSpec.describe('gains typed without .db', :aggregate_failures) do
  let(:session) {
    MB::Sound::Session.new(
      output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      buffer_size: 800, realtime: false, raise_errors: true
    )
  }

  around do |ex|
    old = MB::Sound::Session.monitor_gain
    ex.run
  ensure
    MB::Sound::Session.monitor_gain = old
    MB::Sound::Session.preview_gain = 1
    MB::Sound.live = false
  end

  before {
    in_session {
      MB::Sound.bus(:verb) { |x| x }
      MB::Sound.track(:x) { |c| c.tone.saw.at(0.1) }
      MB::Sound.bg(:y, 0.1.constant, fade: 0)
    }
    session.process_buffer
  }
  after { session.close }

  def in_session(&block) = MB::Sound::Session.with_context(session: session, &block)
  def knob(name) = session.knobs[name].latest_value

  def region_gain(gain)
    MB::Sound::Sampler::Instrument.new { |i| i.region(MB::Sound::Sample.new([Numo::SFloat.ones(100)]), gain: gain) }.regions[0].gain
  end

  # How each is typed, and what it set.
  words = {
    'master_gain' => [->(g) { MB::Sound.master_gain(g) }, -> { session.master_gain }],
    'monitor_gain' => [->(g) { MB::Sound.monitor_gain(g) }, -> { MB::Sound::Session.monitor_gain }],
    'preview_gain' => [->(g) { MB::Sound.preview_gain(g) }, -> { MB::Sound::Session.preview_gain }],
    'level' => [->(g) { MB::Sound.level(:y, g) }, -> { knob(:"y/level") }],
    'track level:' => [->(g) { MB::Sound.track(:x, level: g) { |c| c.tone.saw.at(0.1) } }, -> { knob(:"x/level") }],
    'key_level' => [->(g) { MB::Sound.key_level(:y, g) }, -> { knob(:"y/key") }],
    'feed' => [->(g) { MB::Sound.feed(:y, :verb, g) }, -> { knob(:"y>verb") }],
    'send:' => [->(g) { MB::Sound.bg(:z, 0.1.constant, send: { verb: g }) }, -> { knob(:"z>verb") }],
    'pre_send:' => [->(g) { MB::Sound.bg(:z, 0.1.constant, pre_send: { verb: g }) }, -> { knob(:"z>verb") }],
    'a region\'s gain:' => [->(g) { @gain = region_gain(g) }, -> { @gain }],
  }

  words.each do |word, (type, read)|
    it "#{word}: dB at the prompt, with a warning; an error in a script; 0 to 1 as it was" do
      expect { in_session { instance_exec(-6, &type) } }.to raise_error(ArgumentError, /-6 is a linear gain.*for -6 dB write -6\.db/)

      MB::Sound.live = true
      expect { in_session { instance_exec(-6, &type) } }.to output(/-6 is read as -6 dB in live mode; write -6\.db/).to_stderr
      5.times { session.process_buffer }
      expect(instance_exec(&read).to_f).to be_within(1e-6).of(-6.db)

      expect { in_session { instance_exec(0.25, &type) } }.not_to output.to_stderr
      5.times { session.process_buffer }
      expect(instance_exec(&read).to_f).to be_within(1e-6).of(0.25)
    end
  end

  it 'reads render(stem_gain:) so too' do
    dir = tmp_path('stems')
    go = -> { MB::Sound.render(tmp_path('mix.flac'), seconds: 0.1, gain: 1, stems: dir, stem_gain: -6, overwrite: true) { MB::Sound.bg :a, 0.5.constant, fade: 0 } }
    expect(&go).to raise_error(ArgumentError, /stem_gain: -6 .*write -6\.db/)
    MB::Sound.live = true
    expect(&go).to output(/stem_gain: -6 is read as -6 dB/).to_stderr
    stem = MB::Sound.read(Dir[File.join(dir, '*.flac')].first)[0]
    expect(stem[stem.length / 2]).to be_within(1e-3).of(0.5 * -6.db)
  end
end

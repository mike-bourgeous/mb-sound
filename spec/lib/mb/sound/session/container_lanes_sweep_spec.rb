# Live knobs M1a's flag "a library synth's lanes fail the build-order
# match" as a check: every shipped synth preset, designed (a container),
# builds with each lane's declared parameters matching the first lane's,
# so one cell can serve every lane (plan.md section 1: lanes are the first
# group, matched by build order).  The plan measured 62 of 62 multi-lane
# library synths with the same shape (research-knobs-plan2); this keeps it.
RSpec.describe('containers over the library\'s synth presets', :slow) do
  PRESETS = Dir[File.expand_path('../../../../../presets/*.mbg.rb', __dir__)].select { |f|
    File.foreach(f).first(12).any? { |l| l.include?('kind: :synth') }
  }.map { |f| File.basename(f, '.mbg.rb').to_sym }.sort.freeze

  before { allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(false) }

  after { MB::Sound.rewind }

  it "finds the synth presets (#{PRESETS.length})" do
    expect(PRESETS.length).to be >= 60
  end

  PRESETS.each do |name|
    it "gives #{name}'s lanes one cell per parameter path" do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      begin
        s.container_track!(:x)
        begin
          MB::Sound::Session.with_context(session: s) do
            MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C2, MB::Sound::E3).n8.loop, name)
            MB::Sound.bg(:x)
          end
        rescue MB::Sound::Arrangement::PatchCheck::PatchError => e
          raise unless e.message.include?('SourceMismatch') # (a drum kit preset played by notes it has no voice for)
          skip "#{name} plays drum voices: #{e.message[/Nothing in .*/]}"
        end
        2.times { s.process_buffer }
        c = s.container?(:x)
        cells = c.knobs.select { |k| k.cell&.container.equal?(c) }
        # (a kit's voices declare no parameters yet: lp4 and ADSR envelopes do)
        # (every cell is one knob, read by a node in each lane that built it)
        cells.each { |k| expect(s.knob_named(k.name)).to equal(k) }
      ensure
        s.close
      end
    end
  end
end

# A line typed again right after its last landing, while its knob still glides
# to that line's number (sound_nudge_spec met it about once in a hundred runs;
# the prompt's number nudge does it in a second of playing).
RSpec.describe('Session: a line typed again while its knob glides', :aggregate_failures) do
  before { MB::Sound.live = true }
  after { MB::Sound.live = false }

  let(:s) {
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 240),
      channels: 2, buffer_size: 128, realtime: false, raise_errors: true
    )
  }
  after { s.close }

  def run(&block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def line(cutoff) = run { track(:t, q: 1) { |c| c.hz.ramp.at(-20.db).filter(:lowpass, cutoff: cutoff, quality: 2) } }
  def cutoff = s.knob_named(:'t/filter/cutoff')
  def blocks(n) = n.times { s.process_buffer }

  # Plays 1200, types 1201, and goes to a block in the middle of the glide there.
  def glide
    line(1200)
    run { bg :t, seq(MB::Sound::A2).n1.loop }
    blocks(100)
    line(1201)
    400.times { s.process_buffer; break if cutoff.value > 1200.1 }
    expect(cutoff.value).to be_between(1200.1, 1200.99)
  end

  it "goes on from the last line's number, with no word of an edit, and undo goes back to it" do
    glide
    expect { line(1202) }.not_to output(/the code changed it/).to_stdout
    blocks(800)
    expect(cutoff.value).to eq(1202)
    run { undo }
    blocks(800)
    expect(cutoff.value).to eq(1201)
  end

  it 'still names an edit by hand made just before the line, by its whole number' do
    glide
    run { turn :'t/filter/cutoff', 1500 }
    blocks(1)
    expect { line(1202) }.to output(/the code changed it to 1202.*1500/).to_stdout
  end

  it 'names an exact jump typed in the glide, before the next block' do
    glide
    run { turn :'t/filter/cutoff', 1500, smooth: 0 }
    expect { line(1202) }.to output(/the code changed it to 1202.*1500/).to_stdout
  end

  # (the line wasn't played at all: its knob seemed turned by hand)
  it "plays a panel knob's new default, and undo goes back to the last one" do
    panel = ->(hz) { run { track(:t, q: 1) { |c| c.hz.ramp.at(-20.db).filter(:lowpass, cutoff: param(:cutoff, hz.hz), quality: 2) } } }
    panel.(600)
    run { bg :t, seq(MB::Sound::A2).n1.loop }
    blocks(100)
    panel.(700)
    k = -> { s.knob_named(:'t/cutoff') }
    400.times { s.process_buffer; break if k.().value > 601 }
    expect(k.().value).to be_between(601, 699)
    panel.(800)
    blocks(800)
    expect(k.().value).to eq(800)
    run { undo }
    blocks(800)
    expect(k.().value).to eq(700)
  end

  it 'takes a ramp over bars where it is' do
    glide
    blocks(100)
    run { turn :'t/filter/cutoff', 3000, over: 4 }
    blocks(300)
    at = cutoff.value
    expect(at).to be_between(1300, 2900)
    expect(cutoff.given_value).to eq(at)
  end
end

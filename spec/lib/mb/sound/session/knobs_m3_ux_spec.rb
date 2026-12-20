require 'mb/sound/help'

# The M3 UX test's small friction (live knobs M3, operands as map nodes):
# did-you-mean toward a cable's amount, the removed mod_scale/mod_sum
# naming what replaced them, help for operands, `help .at`'s own page, a
# refused track's `design`, and `0.3.lfo`.
RSpec.describe('live knobs M3 UX friction', :aggregate_failures) do
  RIFF_M3UX = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
    @sessions << s
    s
  end

  def suggestions(&block)
    block.call
    raise 'no error'
  rescue NoMethodError => e
    MB::Sound::ErrorFormat.message_and_suggestions(e)[1]
  end

  it 'suggests a cable\'s amount for its path, its word alone, or its word shortened (friction 1)' do
    s = session
    paths = %i[wah/lp4/cutoff wah/lp4/cutoff/env.amount wah/lp4/resonance wah/lp4/resonance/lfo.amount wah/env/decay]
    expect(s.path_suggestions(:"wah/lp4/cutoff/env", paths)).to eq([:"wah/lp4/cutoff/env.amount"])
    expect(s.path_suggestions(:"wah/lp4/cutoff/env.amt", paths)).to eq([:"wah/lp4/cutoff/env.amount"])
    expect(s.path_suggestions(:"wah/lp4/cutoff/amount", paths)).to eq([:"wah/lp4/cutoff/env.amount"])
    expect(s.path_suggestions(:"wah/lp4/resonance/lfo.amnt", paths)).to eq([:"wah/lp4/resonance/lfo.amount"])
    expect(s.path_suggestions(:"wah/lp4/cutof", paths)).to eq([:"wah/lp4/cutoff"]) # (as before)

    # (through a turn on a designed track)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        track(:wah, RIFF_M3UX) { |v| e = v.env(0.002, 0.3, 0, 0.2); v.hz.saw.lp4(e * 1500 + 250) * 0.5 }
        design :wah
      }
    }
    2.times { s.process_buffer }
    expect {
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"wah/lp4/cutoff/env", 1800) }
    }.to raise_error(ArgumentError, %r{wah/lp4/cutoff/env\.amount})
  end

  it 'says what replaced mod_scale and mod_sum, in errors and in help (friction 2)' do
    expect(suggestions { MB::Sound.mod_scale(300, {}) }.first).to start_with('mod_scale is now around: env.around(300, 2.oct)')
    expect(suggestions { 220.hz.saw.mod_sum(1) }.first).to start_with('mod_sum is now around: lfo.around(0.5, 0.2)')
    page = MB::Sound.help(:mod_scale).to_s
    expect(page).to include('mod_scale is now around')
    expect(page).not_to include('mod_samples')
  end

  it 'finds operands in help, and help :around speaks plainly (friction 3)' do
    expect(MB::Sound.help(/operand/).to_s).to include(':knobs', 'node.around')
    around = MB::Sound.help(:around).to_s
    expect(around).not_to include('MapNode', 'live knobs M1a')
    expect(around).to include('env * 1500 + 250')
  end

  # (friction 4, measured: the loop was the test's harness, which ran
  # `help .at` as Ruby, `help.at`, the topic; the console reads the text
  # and opens the method's page, as the :at topic says)
  it 'opens .at\'s own page from the console\'s help .at (friction 4)' do
    cb = MB::Sound.module_eval('binding')
    expect(MB::Sound::Help.page_for_text('.at', cb).to_s).to include('Scales this node')
    expect(MB::Sound.help(:at).to_s).to include("Each one's page (arguments, examples): help .at")
  end

  it 'says a refused track\'s error again on design, not an init voice under its name (friction 7)' do
    s = session
    MB::Sound::Session.with_context(session: s) {
      expect { MB::Sound.instance_eval { track(:h, RIFF_M3UX) { |v| v.hz.saww } } }.to raise_error(MB::Sound::Arrangement::PatchCheck::PatchError)
      expect { MB::Sound.design(:h) }.to raise_error(ArgumentError, /track :h wasn't defined: its patch raised NoMethodError.*design :h, :init/)
      expect(s.arrangement.tracks).not_to have_key(:h)
      expect(MB::Sound.design(:h, :init).to_s).to include('init on track :h (new)')
    }
  end

  it 'names 0.3.hz.lfo for 0.3.lfo (friction 8)' do
    expect(suggestions { 0.3.lfo }).to eq(['0.3.hz.lfo (an LFO\'s rate is a frequency: 0.3.hz.lfo; 2.bars.lfo follows the tempo)'])
  end
end

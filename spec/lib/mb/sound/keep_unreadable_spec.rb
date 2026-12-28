require 'json'
require 'mb/sound/help'

# A saved file that can't be read is never written over (fit-keep-1): with a
# typo from an edit by hand, half written, or from a newer mb-sound, it used
# to count as absent, and the next save replaced what it held.  Each place
# that reads such a file and then writes it stops, names the file, and says
# what is wrong with it.  (Fits: hand_tune/save_spec.rb.  Surface mappings
# and learned controllers: surface_methods_spec.rb, surface/generic_spec.rb.)
RSpec.describe('Saving over a file that can\'t be read', :aggregate_failures) do
  # { what is wrong => [the saved text made so, the reason given] }
  RUBY_BREAKS = {
    'a typo' => [->(t) { "#{t}\n(((" }, /line \d+: syntax error: /],
    'half of it' => [->(t) { t[0, t.rindex(/[(\[]/) + 1] }, /line \d+: syntax error: /],
    'a newer format' => [->(t) { t.sub(/^(graph|library) (\d+)/) { "#{$1} #{$2.to_i + 1}" } }, /line \d+: .*newer than this mb-sound reads/],
    # (old-forms-1: each read as nothing there, or as nothing to keep)
    'an older format' => [->(t) { t.sub(/^(graph|library) (\d+)/) { "#{$1} #{$1 == 'graph' ? 17 : 9}" } },
                          %r{line \d+: this is (graph format 17|library format 9), older .* bin/convert_saved\.rb --to DIR \S+ writes it in today's; convert it, }],
  }.freeze
  JSON_BREAKS = {
    'a typo' => [->(t) { t.sub(':', ' ') }, /\S/],
    'half of it' => [->(t) { t[0, t.length / 2] }, /\S/],
    'another shape' => [->(t) { "[#{t}]" }, /expected names and values, got Array/],
  }.freeze

  let(:lib) { MB::Sound::Library }
  let(:user) { File.dirname(tmp_path('user/x')) }
  let(:target) { File.dirname(tmp_path('target/x')) }
  let(:graph) { MB::Sound::GraphIO.load("inputs :input\nparam :mix, 0.25\n(input * mix).softclip(0.5, 1.0)", inputs: { input: 1.constant }) }

  around do |ex|
    old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS', 'MB_SOUND_HELP_DIR', 'MB_SOUND_UI_DIR')
    ENV.delete('MB_SOUND_PRESETS')
    ENV['MB_SOUND_USER_PRESETS'] = user
    ENV['MB_SOUND_HELP_DIR'] = File.dirname(tmp_path('help/x'))
    ENV['MB_SOUND_UI_DIR'] = File.dirname(tmp_path('ui/x'))
    lib.reload!
    ex.run
  ensure
    %w[MB_SOUND_USER_PRESETS MB_SOUND_PRESETS MB_SOUND_HELP_DIR MB_SOUND_UI_DIR].each { |k| ENV[k] = old[k] }
    lib.reload!
  end

  # Breaks the file at +path+ with +change+, runs the block, and expects the
  # file as it was, with nothing left beside it.
  def keeps(path, change)
    bad = change.(File.read(path))
    File.write(path, bad)
    beside = Dir.children(File.dirname(path)).sort
    yield
    expect(File.read(path)).to eq(bad)
    expect(Dir.children(File.dirname(path)).sort).to eq(beside)
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  def refusal(path, why) = /#{Regexp.escape(path)} can't be read, so nothing was written: .*#{why}/

  it 'says nothing about a file that reads, or that isn\'t there' do
    path = tmp_path('x.txt')
    internal = MB::Sound::Internal
    expect(internal.unreadable(path) { raise 'not asked' }).to be_nil
    File.write(path, 'x')
    expect(internal.unreadable(path) { |p| File.read(p) }).to be_nil
    expect(internal.unreadable(path) { |p| raise "#{p}:12: a typo\nmore" }).to eq('line 12: a typo')
    expect { internal.readable!(path, instead: 'mend it') { raise 'odd' } }.to raise_error(ArgumentError, "#{path} can't be read, so nothing was written: odd; mend it")
  end

  RUBY_BREAKS.each do |what, (change, why)|
    describe "with #{what}" do
      it 'stops save! and GraphIO.save, for a document and a bundle' do
        path = nil
        expect { path = MB::Sound.save(:quarter, graph, tags: %i[quiet], about: 'A quarter') }.to output(/Saved quarter/).to_stdout
        keeps(path, change) do
          expect { expect(MB::Sound.save!(:quarter, graph)).to be_nil }.to output(/Not saved: #{refusal(path, why)}/).to_stderr
        end

        bundle = MB::Sound::GraphIO.save(File.join(target, 'b.mbg.rb'), graph, bundle: true)
        keeps(bundle, change) do
          expect { MB::Sound::GraphIO.save(File.join(target, 'b.mbg.rb'), graph) }.to raise_error(MB::Sound::GraphIO::DumpError, refusal(bundle, why))
        end
      end

      it 'stops saving a track\'s sound over it' do
        path = MB::Sound::GraphIO.save(File.join(user, 'sound.mbg.rb'), graph)
        text = File.read(path)
        keeps(path, change) do
          entry = Struct.new(:location).new(File.join(target, 'from.mbg.rb'))
          expect { lib::Saving.write_text(path, text, entry) }.to raise_error(ArgumentError, refusal(path, why))
        end
      end

      it 'stops save! of a generator, and promote and promote! into it' do
        file = "library #{lib::FORMAT}\n\nchorus :other, rates: [0.2], min: 0.001, max: 0.004\n"
        gen = write(File.join(user, 'gen/riff.rb'), file)
        keeps(gen, change) do
          expect { lib::Saving.save_generator(:riff, MB::Sound.seq(60).n4, replace: true, bump: false) }.to raise_error(ArgumentError, refusal(gen, why))
        end
        File.delete(gen)

        write(File.join(user, 'fx/mine.rb'), "reverb :big_plate, room_size: 0.6, decay: 3.5\n")
        MB::Sound::GraphIO.save(File.join(user, 'half.mbg.rb'), graph)
        lib.reload!
        shelf = write(File.join(target, 'fx/mine.rb'), file)
        keeps(shelf, change) do
          expect { MB::Sound.promote(:big_plate, family: :reverb, to: target) }.to raise_error(ArgumentError, refusal(shelf, why))
        end
        document = MB::Sound::GraphIO.save(File.join(target, 'half.mbg.rb'), graph)
        keeps(document, change) do
          expect { MB::Sound.promote!(:half, to: target) }.to raise_error(ArgumentError, refusal(document, why))
        end
      end

      it 'stops pinning in it' do
        pins = write(File.join(target, lib::Pins::FILE), "library #{lib::FORMAT}\n\nchorus :other, rates: [0.2], min: 0.001, max: 0.004\n")
        hall = lib.index.lookup(:reverb, :hall, note: false)
        keeps(pins, change) do
          expect { lib::Pins.write(target, [hall]) }.to raise_error(MB::Sound::GraphIO::LoadError, /#{Regexp.escape(pins)}:\d+: /)
        end
      end
    end
  end

  JSON_BREAKS.each do |what, (change, why)|
    it "keeps finished lessons and the phones blend in a file with #{what}" do
      history = MB::Sound::Help::History
      history.complete(:one)
      keeps(history.path, change) do
        expect { history.complete(:two) }.to output(/#{Regexp.escape(history.path)} can't be read, so finishing :two wasn't recorded: .*#{why}/).to_stderr
        expect(history.load).to eq({})
      end

      prefs = MB::Sound::Session::Cue::Prefs
      prefs.write(cue_mix: 0.25)
      keeps(prefs.path, change) do
        expect { prefs.save_cue_mix(0.5) }.to raise_error(ArgumentError, refusal(prefs.path, why))
        expect { prefs.note_split_warned }.to output(refusal(prefs.path, why)).to_stderr
        expect(prefs.read).to eq({})
      end
      expect(MB::Sound::Session.cue_mix_default).to eq(0)
    end
  end

  # (layouts have no format number: one from a newer mb-sound has words this
  # one doesn't know)
  {
    'a typo' => "layout :mine do\n  cols { pane :meters }\nend\n(((",
    'half of it' => "layout :mine do\n  cols {",
    'words it doesn\'t know' => "layout :mine do\n  hologram :meters\nend\n",
  }.each do |what, bad|
    it "stops ui.save over a layout with #{what}" do
      ui = MB::Sound::UI
      text = "layout :mine do\n  cols { pane :meters }\nend\n"
      path = ui.save_layout_text(:mine, text)
      ui.save_layout_text(:mine, text) # (one that reads is replaced, as ever)
      keeps(path, ->(_) { bad }) do
        expect { ui.save_layout_text(:mine, text) }.to raise_error(ArgumentError, refusal(path, /line \d+: /))
      end
    end
  end
end

require_relative '../../../../support/surface_rehearsal'

# On every page a fader turns what its column says, and still does after a
# cable, a second control, a link, another sound and back, an effect in
# `fx`, and `undo` (the maintainer on live knobs: the same parameter in the
# same place).  Both units pretended: spec/support/surface_rehearsal.rb.
RSpec.describe 'every fader of every page', :aggregate_failures do
  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:attach_live_midi).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @gain = MB::Sound::Session.monitor_gain
  end

  after do
    @rig&.close
    MB::Sound::Session.monitor_gain = @gain
  end

  NOTES = 'seq(C3, E3).n1.loop'.freeze
  DRUMS = "grid(kick: 'x...', snare: '..x.').loop".freeze

  # (not the drones and neon_poly, whose settings leave the inspector's
  # rows as a phase or an LFO's depth is first touched, nor a sound whose
  # crusher leaves out its dither, which is two knobs once touched, nor
  # bamboo_flute, where a delay in `fx` loses its row once its time and
  # feedback are knobs: SurfaceFirstTouch::KNOWN_SHRINKS, and the design
  # note's open list)
  # What is swept: [name, its line, the line of another sound, a part of the
  # set].  The bus and the master have track :s playing into them.
  SOUNDS = [
    *%w[acid init house_bass jungle_keys dnb_pad dub_siren partial_keys funk_choir house_organ growl_bass].map { |n|
      [n, "track :t, #{NOTES}, L.inst.#{n}; bg :t", 'track :t, L.inst.reed_piano', :t]
    },
    *%w[tr808 tr909].map { |n| [n, "track :t, #{DRUMS}, L.kit.#{n}; bg :t", "track :t, L.kit.#{n == 'tr808' ? 'tr909' : 'tr808'}", :t] },
    ['a bus', 'bus(:t) { |s| s.delay(0.3, feedback: 0.4).reverb(:hall, mix: 1).softclip(0.5, 0.9) }', 'bus(:t) { |s| s.chorus }', :t],
    ['the master', 'master { |m| m.hp1(30).softclip(0.5, 0.95) }', 'master { |m| m.compress }', :master],
  ].freeze

  # Every page's faders moved (of a kit's many: the first three and each
  # sixth), with the KRONOS on the same columns.  +near+: the page of that
  # knob and one other, another each time (all of them in the whole sweep).
  def check(r, what, follow: [], wait: 0.9, near: nil)
    pages = r.pages
    if near && !SweepSample::WHOLE
      title = r.places[near]&.[](1)
      @turn = (@turn || 0) + 1
      pages = [pages.find { |t, *| t == title }, pages[@turn % pages.length]].compact.uniq
    end
    pages = pages.first(3) + pages.drop(3).each_slice(6).map(&:first) if pages.length > 8
    expect(pages).not_to be_empty
    wrong = pages.flat_map do |_, i, j|
      r.page!(i, j)
      out = r.misturned(follow: follow, wait: wait)
      # (a slider has no motor to touch a number first with: it turns knobs)
      s = r.sliders
      knobs = r.columns.map { |k| k if k && r.knob(k) }
      out << "#{r.title}: sliders #{s.inspect}, faders #{knobs.inspect}" unless s == knobs
      out
    end
    expect(wrong).to eq([]), "#{what}:\n  #{wrong.join("\n  ")}"
  end

  # The knobs of +before+ that aren't where they were.
  def expect_places(r, what, before)
    now = r.places
    moved = before.reject { |k, at| now[k] == at }
    expect(moved).to eq({}), "#{what}: moved #{moved.map { |k, at| "#{k} #{at.inspect} -> #{now[k].inspect}" }.join('; ')}"
  end

  # (one sound at a time, a sample of them in the slow tier: SweepSample)
  SweepSample.take(SOUNDS, 2).each do |name, line, other, part|
    it "turns what its column says, whatever happened before: #{name}", :slow, :swept, render_budget: { seconds: 1800, reason: 'moves every fader after each change' } do
      r = @rig = SurfaceRehearsal.new
      r.type 'track :o, seq(C2).n1.loop, :init; level :o, -30.db; bg :o'
      r.type line
      r.type "track :s, #{NOTES}, L.inst.acid#{', send: { t: -6.db }' if part == :t}; bg :s" unless line.start_with?('track')
      r.bar
      r.type "design #{part.inspect}"
      r.kronos(follow: :design)
      check(r, 'as built', wait: 2.2)

      # (two oscillators alike are one row till one is touched: the other's
      # phase is a number of the code again in the next sound)
      places = r.places.select { |x, _| r.knob(x) }
      k = places.keys.find { |x| x.end_with?('cutoff', 'decay', 'threshold') && r.knob(x) } || places.keys.find { |x| r.knob(x) }
      r.type "wire #{k.inspect}, 0.7.hz.lfo, 0.1"
      expect_places(r, "a cable on #{k}", places)
      check(r, "a cable on #{k}", near: k)

      r.type "learn #{k.inspect}"
      was = r.value(k)
      r.kronos_move({ switch3: 1.0 })
      expect(r.value(k)).not_to eq(was)
      expect_places(r, 'a second control', places)
      check(r, 'a second control', near: k)

      r.type "link #{k.inspect}, :\"o/cutoff\""
      follow = [k, :'o/cutoff']
      expect_places(r, 'a link', places)
      check(r, 'a link', follow: follow, near: k)

      r.type other, 2.6
      r.type 'undo', 2.6
      expect_places(r, 'another sound, undone', places)
      check(r, 'another sound, undone', follow: follow, near: k)

      r.type other, 2.6
      check(r, 'another sound', follow: follow, near: k)
      r.type line, 2.6
      expect_places(r, 'another sound and back', places)
      check(r, 'another sound and back', follow: follow)

      if line.start_with?('track')
        r.type 'fx :t, ->(s) { s.delay(0.2, feedback: 0.3) }', 2.6
        expect_places(r, 'an effect', places)
        check(r, 'an effect', follow: follow)
      end
      # (the last page's moves, never the line before them)
      r.columns.compact.uniq.first(3).each { r.type 'undo', 0.5 }
      r.run(4)
      expect_places(r, 'undone', places)
      check(r, 'undone', follow: follow, wait: 2.2)
    end
  end
end

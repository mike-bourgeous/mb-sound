# Synth voices with a multi-output node (a unison's spread, a pan, a filter
# bank's channels) over a clip that ends while notes are still releasing:
# planned and grouped, they give the unplanned samples in every channel.
#
# When a clip's stream ends, its envelopes leave the plans, each lane's
# regions run a block unfused, and the rebuild hands blocks already computed
# to the new regions.  Two things went wrong there (unison-crash-1):
#
# - A hand-off kept only output 0, and the other outputs were read from the
#   program's copies, which an unfused block doesn't write: the right channel
#   replayed an older block, or raised "undefined method '[]' for nil" in a
#   region that had never run planned (its player stopped).
# - Once a lane had ended, each read of its nil ran the lane group again, so
#   the lanes still sounding skipped ahead.
RSpec.describe('Multi-output voices over a clip that ends', :aggregate_failures) do
  around do |ex|
    old = [MB::Sound::Plan.enabled, MB::Sound::Plan.lanes]
    ex.run
  ensure
    MB::Sound::Plan.enabled, MB::Sound::Plan.lanes = old
    MB::Sound.rewind
  end

  # What a voice plays, given its V, its frequency (with a pitch envelope,
  # or not), and its amplitude envelope.
  voices = {
    'a unison' => ->(v, f, e) { f.unison(3, spread: 0.5) { |p| p.saw }.lp4(800) * e },
    'a unison with a vibrato per copy' => ->(v, f, e) { f.unison(3, spread: 0.5) { |p| p.vibrato(4.2..5.6, depth: 0.05).saw }.lp4(800) * e },
    'a moving pan' => ->(v, f, e) { (f.saw * 0.5).pan(3.hz.lfo.sine).lp4(800) * e },
    'a pan after its envelope' => ->(v, f, e) { (f.saw * e).pan(-0.4).filter(:highpass, cutoff: 200) },
    'a stereo filter bank' => ->(v, f, e) { (f.saw.pan(0.3)).peq({ 400 => 6.db, 1500 => -6.db }) * e },
  }

  # The channels of +blocks+ blocks of a synth playing +voice+, joined, and
  # the Synth.  With +late+ (a seed) rebuilds land some blocks later, as
  # the live worker's do (PlanSpecHelpers.late_rebuilds).
  def render(voice, planned, bend: false, release: 1.0, voices: 6, notes: nil, blocks: 110, size: 800, late: nil)
    if late
      return PlanSpecHelpers.late_rebuilds(late) { |r|
        render(voice, planned, bend: bend, release: release, voices: voices, notes: notes, blocks: blocks, size: size) { r.apply }
      }
    end

    MB::Sound::Plan.enabled = planned
    MB::Sound::Plan.lanes = true
    MB::Sound.rewind
    MB::Sound.with_seed(0) {
      clip = notes || MB::Sound.seq(MB::Sound::C3, MB::Sound::E4, [MB::Sound::C4, MB::Sound::G4], MB::Sound::R).n16
      g = clip.synth(voices: voices) { |v|
        f = bend ? v.hz.transpose(v.env(0, 0.09, 0, 0.05, gm: false).no_velocity * -0.4) : v.hz
        instance_exec(v, f, v.env(0.07, 0.45, 0.75, release, gm: false), &voice)
      }
      out = Array.new(g.outputs.length) { [] }
      blocks.times do
        yield if block_given?
        bufs = g.outputs.map { |o| o.sample(size) }
        break if bufs.any?(&:nil?)

        bufs.each_with_index { |b, c| out[c] << b.dup }
      end
      [out.map { |list| SpecBuffers.join(list) }, g.graph.grep(MB::Sound::Synth).first]
    }
  end

  voices.each do |name, voice|
    it "plays #{name} as unplanned, in every channel" do
      [true, false].product([0.3, 1.0]).each do |bend, release|
        ref, = render(voice, false, bend: bend, release: release)
        got, synth = render(voice, true, bend: bend, release: release)
        label = "pitch envelope #{bend}, release #{release}"
        expect(synth.lane_groups.groups).not_to be_empty, label
        expect(ref.length).to eq(2)
        expect(ref[0].abs.max).to be > 0.05, label
        expect(got.map(&:length)).to eq(ref.map(&:length)), label
        ref.each_index { |c| expect(got[c]).to eq(ref[c]), "#{label}: channel #{c} differs" }

        2.times do |seed|
          late, = render(voice, true, bend: bend, release: release, late: seed)
          ref.each_index { |c| expect(late[c]).to eq(ref[c]), "#{label}, rebuilt late (#{seed}): channel #{c} differs" }
        end
      end
    end
  end

  # Two resonators of different lengths on the note's frequency: the reads of
  # voices that had ended took one of them so far ahead that the shared
  # frequency's Tee overflowed (BranchBufferOverflow) about a second after
  # the clip, or, without the filters, it played wrong samples.
  [true, false].each do |filtered|
    it "plays resonators of different lengths sharing a frequency (#{filtered ? 'filtered' : 'plain'})" do
      voice = ->(v, _f, _e) {
        [[0.1, -0.5], [2.0, 0.3]].map { |decay, where|
          ping = v.trigger.ping(v.freq, decay: decay)
          (filtered ? ping.filter(:lowpass, cutoff: v.freq * 3) : ping).pan(where)
        }.inject(:+)
      }
      notes = -> { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::C5).n8 }
      ref, = render(voice, false, voices: 3, notes: notes.(), blocks: 300)
      got, = render(voice, true, voices: 3, notes: notes.(), blocks: 300)
      expect(ref[0].abs.max).to be > 0.05
      expect(got).to eq(ref)
    end
  end

  # The frequency moves here, so it is a lane group's member too, and a voice
  # that ended reads it again.  That moved the other voices' vibrato ahead
  # (0.0009 off; 0.0075 with the second decays, whose voice ends in a block
  # that regroups the lanes).  Not exact yet: the ending voice itself still
  # runs once too often (design/notes/plan_layer.md, Open).
  [[[0.3, 2.0], nil], [[0.1, 0.6], /more data than requested/]].each do |decays, warning|
    it "keeps the other voices in time when one with a moving frequency ends (decays #{decays.join(' and ')})" do
      voice = ->(v, _f, _e) {
        f = v.freq * (5.hz.lfo.sine * 0.05 + 1)
        decays.zip([-0.5, 0.3]).map { |decay, where| v.trigger.ping(f, decay: decay).filter(:lowpass, cutoff: f * 3).pan(where) }.inject(:+) * 0.3
      }
      notes = -> { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::C5).n8 }
      ref, = render(voice, false, voices: 3, notes: notes.(), blocks: 300)
      got = nil
      play = -> { got, = render(voice, true, voices: 3, notes: notes.(), blocks: 300) }
      # (a planned voice ending inside a block warns, with lane groups off too)
      warning ? expect(&play).to(output(warning).to_stderr) : play.call
      expect(got.map(&:length)).to eq(ref.map(&:length))
      expect(ref.zip(got).map { |a, b| (a - b).abs.max }.max).to be < 2e-4
    end
  end

  it 'plays the same with the plan kernels in Ruby' do
    voice = voices['a unison with a vibrato per copy']
    ref, = render(voice, false, bend: true, release: 0.3)
    got, = MB::Sound::Kernels.with(fast_plan: :ruby) { render(voice, true, bend: true, release: 0.3) }
    expect(got).to eq(ref)
  end
end

# The song voices (instruments that first played in songs; each is also a
# preset, checked against its document in save_presets_spec.rb).  Each
# plays like the code its song played it with: those voices are copied
# below as test oracles, written as the songs wrote them.
require File.expand_path('../../../bin/synths/song_voices.rb', __dir__)

RSpec.describe('bin/synths/song_voices.rb') do
  after { MB::Sound.rewind }

  # A phrase in each voice's register: a held note, an overlapping one
  # (legato for the mono voices' glide), then a chord released at 1.6 s.
  def phrase(name)
    tags = MB::Sound::SONG_VOICES.fetch(name)[:tags]
    base = tags.include?(:bass) ? 29 : tags.include?(:keys) || tags.include?(:pluck) ? 69 : 48
    patch_notes([base, 0, 1.0, 1.0], [base + 7, 0.95, 1.2, 0.7], [base, 1.3, 1.6, 0.9], [base + 4, 1.3, 1.6, 0.9], [base + 7, 1.3, 1.6, 0.9])
  end

  def render(name, seconds = 2.0, source: phrase(name), **knobs)
    MB::Sound.with_seed(0) { render_patch(MB::Sound.song_voice(source, name, **knobs), seconds) }
  end

  # Every channel of +got+ against +expected+: the residual's level under
  # the signal, in dB (the lower of the two lengths).
  def residual_db(got, expected)
    expect(got.length).to eq(expected.length)
    got.zip(expected).map { |a, b|
      n = [a.length, b.length].min
      rms_db(a[0...n] - b[0...n]) - rms_db(b[0...n])
    }.max
  end

  # The songs' voices (test oracles: each song's code for the sound, with
  # MB::Sound methods named where the song ran inside MB::Sound), each as a
  # case: [voice, the song's part, the voice's knobs, the effects after it
  # (a Proc of the dry voice: the effect presets' methods, or a library
  # reverb), the song's code (a Proc of the clip), the gain the song put
  # after the voice, a transpose of the clip, and the residual allowed in dB
  # (nil: bit for bit, or within -120 dB where a knob became a named
  # Constant)].
  SV = MB::Sound
  SONG_VOICE_CASES = [
    # The converted song's bass voice and its bus (its synth seed is the
    # library's, so the saws start in the same phases; the song's cutoff
    # and volume were its controller curves), with touching notes legato
    # (library-tune-1: the song played only overlapping ones so).
    [:clean_reese, 'the converted song\'s bass', { cutoff: 300.0, sweep: 0.0 }, ->(d) { SV.song_voice_effect(d, :bass_echo_bus) }, ->(clip) {
      cutoff = 300.0
      volume = 1.0
      ((SV.synth(clip, voices: 1, seed: SV::CLEAN_REESE_SEED) { |v| (v.hz.glide(0.035).unison(6, detune: 0.32, spread: 0.5) { |p, _i| p.saw }) * v.env(0.004, 0.25, 0.85, 0.06, gm: false) }.filter(:lowpass, cutoff: cutoff, quality: 0.71).filter(:highpass, cutoff: 34.3, quality: 0.7) * volume * -13.7.db).width(0.1).then { |sig| sig.compress(threshold: -25.0.db, ratio: 4.1, attack: 0.00035, release: 0.035, makeup: 0.0.db).then { |s| m = s.mono; m.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay((1r).n4, feedback: 0.62, dry: 0, wet: 0.196, max_delay: 8.0) { |fb| fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071) }.pan(-0.8) + m.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071).delay((15/16r).n4, feedback: 0.68, dry: 0, wet: 0.1988, max_delay: 8.0) { |fb| fb.filter(:lowpass, cutoff: 20000.0, quality: 0.7071).filter(:highpass, cutoff: 107.0, quality: 0.7071) }.pan(0.8) + s * 1.0 } }).then { |x| ms = x.mid_side; SV.channels(ms.left, ms.right.filter(:highpass, cutoff: 500.0, quality: 0.7071)).from_mid_side } * 20.2.db
    }, 1, 0, nil],
    # The converted song's lead and its echo (the init voice then had no
    # library trim).
    [:square_pluck, 'the converted song\'s lead', {}, ->(d) { SV.song_voice_effect(d, :dotted_ping_pong) }, ->(clip) {
      (SV.init_voice(clip, wave1: 0.67, wave2: 0.67, tune2: 0.07, level1: 0.5, level2: 0.5, cutoff: 2000.0, reso: 0.1, fenv: 1.0, release: 0.015, decay: 1.5, sustain: 0.0) * -10.0.db).ping_pong(3.n8, feedback: 0.66, wet: 0.7943).swap
    }, 1, 0, nil],
    [:plain_strings, 'a converted song\'s strings', {}, nil, ->(clip) {
      SV.init_voice(clip, wave1: 1.0, wave2: 1.0, tune2: 0.09, level1: 0.5, level2: 0.5, cutoff: 1500.0, reso: 0.05, fenv: 0.6, fdecay: 2.0, attack: 0.35, decay: 1.0, sustain: 0.85, release: 0.9) * -18.0.db
    }, 1, 0, nil],
    # Odile Farrant's trailer sketch (OdileTrailer.braam) in the library's
    # stadium.
    [:braam, 'Odile\'s braam', {}, ->(d) { SV::L.fx.stadium.(d, mix: 0.35) }, ->(source) {
      cutoff = 180
      open = 3.5
      level = 0.5
      dry = SV.synth(source, voices: 2) { |v|
        fenv = v.env(0.08, 1.2, 0.35, 1.5, gm: false)
        saws = v.hz.unison(5, detune: 0.25, spread: 0.0) { |p, _i| p.saw }
        low = v.hz.transpose(-12).sine
        amp = v.env(0.03, 2.0, 0.6, 1.8, gm: false)
        ((saws.lp4((2 ** (fenv * open)) * cutoff, resonance: 0.35) * 1.6 + low * 0.6).softclip(0.5, 0.95) * amp)
      } * level
      dry.reverb(:stadium, mix: 0.35)
    }, 1, 0, nil],
    # Munro's gr_bass.
    [:pulse_bass, 'Munro\'s bass', {}, nil, ->(clip) {
      cutoff = 160
      n = clip.notes
      # (the wave started over at each note of a track, so the voice says it)
      osc = n.hz.square.pwm(0.3).retrigger.filter(:highpass, cutoff: 60, quality: 0.7)
      env = n.amp_env(0.002, 1.n8.dotted, 0.1, 0.04)
      fenv = n.filter_env(0.002, 0.12, 0.0, 0.05)
      osc.lp4(fenv * 1400 + cutoff, resonance: 0.3) * env * 0.5
    }, 1, 0, nil],
    # Kaede Rowntree's reel_thud.
    [:membrane_thud, 'Kaede\'s thud', { burst: 0.0 }, nil, ->(clip) {
      trig = clip.notes.trigger
      burst = SV.noise(:brown).filter(:lowpass, cutoff: 140, quality: 0.7) * trig.adsr(0.002, 0.09, 0, 0.05, curve: 30)
      head = trig.resonate(:membrane, 46, glide: 5, glide_time: 0.18, decay: 1.4, normalize: true)
      (burst * 1.4 + head * 0.5).softclip(0.6, 0.98).pan(0)
    }, 1, 0, nil],
    # Nev Ashdown's bell piano.
    [:fm_bell_piano, 'Nev\'s bell piano', {}, nil, ->(clip) {
      clip.synth(voices: 6) { |v|
        strike = v.env(0.001, 0.35, 0.05, 0.4)
        (v.hz.fm(v.hz.transpose(24).sine * strike * 900).sine +
         v.hz.transpose(12).sine.at(0.15)) * v.amp_env(0.002, 1.4, 0.0, 0.9)
      }
    }, 1, 0, nil],
    # The panel's subs, each with its oscillators running free (`.free`:
    # sine_sub's, so a touching note doesn't restart the phase): Nev's
    # (night_level) as it is; Munro's (gr_sub) an octave down from its
    # clip; Kez's (signal_box) and Odile's (saltpan)
    # with envelopes of another kind (env rather than amp_env: other
    # curves and velocity), so they are near, not equal (measured over 2 s:
    # -9.9 and -12.4 dB residuals, levels -3.3 and +1.9 dB).
    [:sine_sub, 'Nev\'s sub', {}, nil, ->(clip) {
      clip.synth(voices: 1) { |v| v.hz.sine.free * v.amp_env(0.004, 0.2, 0.9, 0.08) } * 0.42
    }, 0.42, 0, nil],
    [:sine_sub, 'Munro\'s sub', { release: 0.03 }, nil, ->(clip) {
      n = clip.notes
      n.hz.transpose(-12).sine.free * n.amp_env(0.004, 0.2, 0.9, 0.03) * 0.45
    }, 0.45, -12, nil],
    [:sine_sub, 'Kez\'s sub', { attack: 0.003, decay: 0.1, sustain: 1.0, release: 0.03 }, nil, ->(clip) {
      n = clip.notes
      (n.hz.sine.free * n.env(0.003, 0.1, 1, 0.03)) * 0.5
    }, 0.5, 0, -9.5],
    [:sine_sub, 'Odile\'s sub', { attack: 0.003, decay: 0.25, sustain: 0.6, release: 0.06, saw: 0.25 }, nil, ->(clip) {
      SV.synth(clip, voices: 1) { |v|
        (v.hz.sine.free + v.hz.saw.free.lp4(300, resonance: 0.1) * 0.25) * v.env(0.003, 0.25, 0.6, 0.06, gm: false) * 0.55
      }
    }, 1, 0, -12],
    # The fifth pad as its fitted document played it (its chorus and
    # autopan after it).
    [:low_fifth_pad, 'the fitted pad', {}, ->(d) { SV.song_voice_effect(d, :chorus_autopan) }, ->(midi) {
      SV.synth(midi, voices: 8) { |v|
        f = v.hz
        a = f.saw.rnd
        b = f.transpose(-6.9932).saw.rnd * 0.9448
        cut = 669.4 * 2 ** ((v.number - 60) / 12.0 * 0.8095)
        amp = v.env(1.2774, 5.3205, 0.8794, 5.6244, gm: false).no_velocity * (v.velocity * 0.8455 + (1 - 0.8455))
        (a + b).lp4(cut, resonance: 0.3036) * amp * 0.5
      }.chorus(:juno2, mix: 0.66, rate: 0.64).balance(1.n4.dotted.lfo.with_phase(0.0141) * -0.648, law: :constant_power)
    }, 1, 0, nil],
  ].freeze

  # A clip in +name+'s register (the songs played clips), the phrase's
  # notes as a sequence.
  def clip_of(name)
    tags = MB::Sound::SONG_VOICES.fetch(name)[:tags]
    base = tags.include?(:bass) ? MB::Sound::F1 : tags.include?(:keys) || tags.include?(:pluck) ? MB::Sound::A4 : MB::Sound::C3
    MB::Sound.seq(base.n8, base.transpose(7).n8, MB::Sound.seq([base, base.transpose(4), base.transpose(7)]).len(1.n4), MB::Sound::R.n4)
  end

  it 'has a song case for every voice' do
    expect(SONG_VOICE_CASES.map(&:first).uniq).to eq(MB::Sound::SONG_VOICES.keys)
  end

  SONG_VOICE_CASES.each do |name, part, knobs, effects, oracle, gain, transpose, allowed|
    it "plays #{name}#{' and its effects' if effects} like #{part}" do
      MB::Sound.bpm(120)
      clip = -> { transpose == 0 ? clip_of(name) : clip_of(name).transpose(transpose) }
      got = MB::Sound.with_seed(0) {
        dry = MB::Sound.song_voice(clip.(), name, **knobs)
        render_patch((effects ? effects.(dry) : dry) * gain, 0.8)
      }
      expected = MB::Sound.with_seed(0) { render_patch(oracle.(clip_of(name)), 0.8) }
      expect(expected.map { |c| peak_db(c) }.max).to be > -40
      if allowed
        expect(residual_db(got, expected)).to be < allowed, "#{name} as #{part}: #{residual_db(got, expected).round(1)} dB"
      elsif got != expected
        # (a knob read through a named Constant instead of a literal number)
        expect(residual_db(got, expected)).to be < -120, name.to_s
      end
    end
  end

  it 'plays every voice at a usable level, finite' do
    MB::Sound::SONG_VOICES.each_key do |name|
      data = render(name)
      expect(data.length).to be_between(1, 2), name.to_s
      data.each do |c|
        expect(c.isfinite.all?).to be(true), name.to_s
        expect(peak_db(c)).to be_between(-40, 10), "#{name} #{peak_db(c).round(1)}" # (before the library level; six FM voices peak highest)
      end
    end
  end

  MB::Sound::SONG_VOICES.each do |name, s|
    it "reads every knob of #{name}: turning one changes the sound" do
      plain = render(name)
      s[:knobs].each do |knob, (default, range, _description)|
        next if knob == :sync # (hard sync: square_pluck's and plain_strings' oscillators are a fifth of a semitone apart)
        next if name == :low_fifth_pad && %i[decay sustain].include?(knob) # (the phrase's notes end before its 1.3 s attack does)

        other = (default - range.begin).abs > (range.end - default).abs ? range.begin : range.end
        turned = render(name, **{ knob => other })
        diff = plain.zip(turned).map { |a, b| rms_db(a[0...[a.length, b.length].min] - b[0...[a.length, b.length].min]) - rms_db(a) }.max
        expect(diff).to be > -60, "#{name} #{knob} #{default} -> #{other}"
      end
    end
  end

  it 'opens the clean Reese with the mod wheel (CC 1): 83 Hz down, 3.9 kHz up' do
    note = ->(cc) {
      MB::Sound::MIDI::Stream.new(MIDIListSource.new(
        MB::Sound::MIDI::Event.cc_raw(1, cc, time: 0r),
        MB::Sound::MIDI::Event.note_on(41, 0.8, time: 0r), MB::Sound::MIDI::Event.note_off(41, time: 6/10r)
      ))
    }
    down = render(:clean_reese, 0.6, source: note.(0))[0]
    up = render(:clean_reese, 0.6, source: note.(127))[0]
    middle = render(:clean_reese, 0.6, source: patch_notes([41, 0, 0.6, 0.8]))[0]
    highs = ->(d) { 10 * Math.log10(band_share(seconds(d, 0.1, 0.5), 1000, 4000)) }
    expect(highs.(up)).to be > highs.(middle) + 10
    expect(highs.(middle)).to be > highs.(down) + 10
  end

  # library-tune-1: the maintainer heard a click at sine_sub's note-ons ("there's a click on note-on that's annoying
  # when the oscillator phase jumps"): a note taking over a sounding one restarted the sine's phase (a step of up to
  # 45 times a sine's largest one).  Its oscillators run free now.
  it 'plays touching notes on sine_sub without a step in the waveform' do
    line = -> { patch_notes([33, 0, 0.125, 0.8], [36, 0.125, 0.375, 0.8], [31, 0.375, 0.5, 0.8], [33, 0.5, 0.8, 0.8]) }
    [{}, { h2: 0.2, h3: 0.1 }].each do |knobs|
      x = render(:sine_sub, 0.8, source: line.(), **knobs)[0]
      steps = (x[1..] - x[0...-1]).abs
      sine_step = 2 * Math::PI * MB::Sound::C2.frequency / 48000 * x.abs.max # (the line's highest note, C2)
      expect(steps.max).to be < sine_step * (knobs.empty? ? 1.1 : 1.8), "#{knobs.inspect}: #{(steps.max / sine_step).round(2)}x at #{steps.max_index}" # (the 2nd and 3rd harmonics step more: 1.66x at most)
    end
  end

  # library-tune-1: the maintainer's "Still need the legato on the descending notes": notes that touch (one ends as
  # the next starts, as in its song's descending runs) play legato like overlapping ones (the envelope goes on; the
  # pitch glides over +glide+), so turning the glide changes them.
  it 'glides the clean Reese into touching notes, over its glide knob' do
    run = [44, 43, 42, 40, 41, 40, 38, 36].each_with_index.map { |n, i| [n, i / 6r, (i + 1) / 6r, 0.8] }
    plain = render(:clean_reese, 1.5, source: patch_notes(*run), cutoff: 1500.0, sweep: 0.0)[0]
    slow = render(:clean_reese, 1.5, source: patch_notes(*run), cutoff: 1500.0, sweep: 0.0, glide: 0.15)[0]
    expect(rms_db(plain - slow) - rms_db(plain)).to be > -20
  end
end

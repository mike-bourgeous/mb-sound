#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# A funk / neo-soul one-man-band looping rig (mouth drums, percussion,
# bass, FM keys, clav, talkbox lead, choir, an audio looper), playable from
# MIDI.
#
# Where they came from: the persona panel experiment of 2026-10-13
# (research branch research-persona-looper, research/persona-panel/looper/),
# in which a fictional persona, Tiko Marvell (a funk / neo-soul live
# looper), built the set "Loop Church" (bin/songs/loop_church.rb) with the
# public API.  The patches moved here so they can be played, reused, and
# saved as presets, named for the genre (patches-2, 2026-10-13).
#
# Patches (-p):
#   beat      mouth drums: a short, dry tr808 kit (kick, snare, hats; GM note
#             map) half through a formant "mouth" (beatbox: true says each
#             drum through its own narrow vowel, sweeping over each bar;
#             wobble: sets the sweep, also for the plain kit)
#   perc      shaker, rim, and congas (GM note map), highpassed
#   bass      a round funk bass: a sine body plus a lowpassed saw opening
#             with velocity; ghost notes are just thumps
#   keys      an FM electric piano: a 1:1 body whose index falls, a 14:1
#             tine bark for hard strikes, auto-pan tremolo
#   clav      a clav-ish stab: a narrow pulse, highpassed and quick
#   talkbox   the lead: a bright buzz an octave below the note through
#             narrow formants opening "u -> o -> a -> e" on every note and
#             moving with the groove (groove:, a mouth opening every
#             eighth, the vowels drifting over 4 bars: vowel_rate:),
#             delayed vibrato, a dotted-eighth echo
#   choir     a soft "ooh" choir (two saws through an alto formant), with
#             the audio looper behind it: --dub (the footswitch) sends the
#             voice into a 4-bar loop that loses 1 - --keep every pass
#
# Every patch is one method taking a MIDI source (Notes, Clip, MIDI file, or
# Stream) and its knobs as keywords: funk_kit, funk_perc, funk_bass_voice,
# funk_keys_voice, funk_clav_voice, funk_talkbox_voice, funk_choir_voice;
# the looper is the effect funk_dub_loop(sig, dub:, keep:).  Each is also a
# preset (presets/funk_*.mbg.rb): `preset :funk_keys, midi: midi`.
#
# Usage:
#     bin/synths/funk.rb                              # live MIDI, the keys
#     bin/synths/funk.rb -p talkbox song.mid lead.flac
#     bin/synths/funk.rb -p choir --dub 1 --keep 0.9 song.mid choir.flac
#
# Snippets (bin/sound.rb, after `load 'bin/synths/funk.rb'`):
#     bpm 96
#     bg :keys, funk_keys_voice(seq([F3, A3, C4, E4].map(&:n4).reduce(:&), R.n4, [F3, B3, E4, A4].map(&:n4).reduce(:&), R.n4).loop)
#     bg :bass, funk_bass_voice(seq(D2, R, R, D2, R, R, A2, C3, R, R, D3, R, F2, R, E2, R).n16.loop)
#     bg :lead, funk_talkbox_voice(seq(A4, R, C5, D5, R, R, F5, E5, D5, R, R, C5, A4, R, R, R).n16.swing(0.57).loop)
#     knob :dub, 1; bg :choir, funk_choir_voice(seq([A3, D4, F4].map(&:n1).reduce(:&)).loop).then { |c| funk_dub_loop(c, dub: knob(:dub)) }

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # Mouth drums: a tr808 kit with short, dry voices (kick, snare, closed
  # and open hats) playing +source+ (a grid Kit, a clip, or MIDI), half of
  # it through a formant filter (+mouth+ wet) so it reads as a mouth more
  # than a machine.
  #
  # +beatbox+ (true, or 0..1) is a much more aggressive mouth: each drum
  # driven into a softclipper (so even the kick's sine has harmonics for
  # the formants to shape) and through its own narrow vowel, as a
  # beatboxer says them: the kick a bass "boo" (u to o), the snare a
  # tenor "ka" (a to e), the hats a soprano "ts" (i); +beatbox+ is the
  # share of those (power), the rest the plain kit.
  #
  # +wobble+ (0..1; 0 for none; by default FUNK_BEAT_WOBBLE with
  # +beatbox+, else 0: the maintainer kept the plain kit still, 2026-10-13)
  # sweeps the mouth's vowels and slides its
  # formants (5 semitones either way at 1; 3 for the beatbox) on a
  # tempo-synced triangle LFO every +wobble_rate+ (a Duration; a bar by
  # default), like a beatboxer's mouth opening and closing over the
  # groove: the plain kit's mouth between "a" and "u" (its o-u vowel at
  # the center), each beatbox drum across its own vowels at its own phase
  # (FUNK_WOBBLE_PHASES).  At a bar, the LFO crosses the center on beats 1
  # and 3 and peaks on 2 and 4, so the two backbeat snares say different
  # vowels (a half-note LFO would cross the center on every beat, and
  # every hit on a beat would say the same thing).  patches-3 (2026-10-13;
  # maintainer on the beatbox render: "Give it some more filter lfo and
  # it's golden"); before, the vowels held still (wobble: 0).
  #
  # +snare_width+ is the beatbox snare's formant width (wider is less
  # resonant): FUNK_BEATBOX_SNARE_WIDTH by default.  +snare_top+ widens
  # its upper formants (2-5, from about 1.1 kHz up) by that much more
  # (FUNK_BEATBOX_SNARE_TOP by default; 1 for the tenor's own vowels):
  # the snare's noise rang them as whistles, while the first formant
  # carries the "ka".
  def self.funk_kit(source, mouth: 0.7, dry: 0.55, level: 2.0, beatbox: false, wobble: nil, wobble_rate: 1.bar, snare_width: FUNK_BEATBOX_SNARE_WIDTH, snare_top: FUNK_BEATBOX_SNARE_TOP)
    voices = {
      kick: { tune: 56, decay: 0.32, tone: 0.25 },
      snare: { tune: 210, decay: 0.16, tone: 0.55, snappy: 0.75 },
      closed_hat: { decay: 0.035, tone: 0.5 },
      open_hat: { decay: 0.22 },
    }
    wobble ||= beatbox ? FUNK_BEAT_WOBBLE : 0
    unless beatbox
      kit = tr808(source, only: voices.keys, velocity_curve: :midi, **voices)
      vowel = if wobble == 0
                kit.formant(:o, :u, morph: 0.4, width: 1.6)
              else
                # (o-u at 0.4 is 0.7 across a-o-u: the sweep opens to "a" and closes to "u")
                lfo = funk_wobble_lfo(wobble_rate)
                kit.formant(:a, :o, :u, morph: lfo * (wobble * 0.4) + 0.7, shift: lfo * (wobble * -5), width: 1.6)
              end
      return (kit * dry + vowel * mouth).softclip(0.7, 0.95) * level
    end

    amount = beatbox == true ? 1.0 : beatbox.to_f
    outs = tr808(source, only: voices.keys, velocity_curve: :midi, outputs: :separate, **voices)
    say = {
      kick: [[:u, :o], :bass, 0.35, 6],
      snare: [funk_snare_vowels(snare_top), :tenor, snare_width, 3],
      closed_hat: [[:i], :soprano, 0.5, 2],
      open_hat: [[:i, :e], :soprano, 0.5, 2],
    }
    said = outs.names.map { |n|
      vowels, voice, width, drive = say.fetch(n)
      morph, shift = 0.5, 0
      unless wobble == 0
        lfo = funk_wobble_lfo(wobble_rate, phase: FUNK_WOBBLE_PHASES.fetch(n, 0))
        morph = lfo * (wobble * 0.5) + 0.5
        shift = lfo * (wobble * 3)
      end
      (outs[n] * drive).softclip(0.3, 0.95).formant(*vowels, morph: morph, shift: shift, voice: voice, width: width) * (3.5 / drive)
    }.reduce(:+)
    mix = said * Math.sqrt(amount)
    mix += outs.names.map { |n| outs[n] }.reduce(:+) * (Math.sqrt(1 - amount) * dry) if amount < 1
    mix.softclip(0.7, 0.95) * level
  end

  # The beatbox snare's formant width in .funk_kit: patches-4
  # (2026-10-13; maintainer on the wobbling beatbox: "With the lfo a little
  # less resonance is acceptable on the snare") widened it from 0.4;
  # patches-5 (2026-10-13; maintainer, preferring 0.4: "I think it's all
  # the formant filter that sounds like a whistle on the snare -- maybe
  # that needs to be wider") went back to 0.4 and widened only the upper
  # formants (FUNK_BEATBOX_SNARE_TOP).
  FUNK_BEATBOX_SNARE_WIDTH = 0.4

  # How much wider than +snare_width+ the beatbox snare's upper formants
  # are (see .funk_kit): patches-5.  At 1 (before), the snare said "ka"
  # through formants 32-52 Hz wide at 1.36, 2.6, and 3.1 kHz, spectrum
  # peaks 19-26 dB over the spectrum around them (whistles); at 4 they
  # stand 13-16 dB out, with the same power per band (within 1 dB below 4
  # kHz).  See .funk_snare_vowels.
  FUNK_BEATBOX_SNARE_TOP = 4.0

  # The beatbox snare's vowels ("a" to "e", the tenor's) with formants 2-5
  # +top+ times as wide and 10 log10(+top+) dB lower, so each passes the
  # same power with a lower, broader peak (the first formant unchanged),
  # as custom vowels (five [Hz, level (Decibels), bandwidth Hz] triples
  # each); the plain
  # Symbols at 1.
  def self.funk_snare_vowels(top)
    return [:a, :e] if top == 1
    [:a, :e].map { |v|
      GraphNode::Formant::VOICES[:tenor][v].map.with_index { |(hz, db, bw), i|
        i == 0 ? [hz, db.db, bw] : [hz, (db - 10 * Math.log10(top)).db, bw * top]
      }
    }
  end

  # .funk_kit's vowel LFO depth with +beatbox+ (the plain kit's is 0).
  FUNK_BEAT_WOBBLE = 0.8

  # The beatbox drums' phases in .funk_kit's vowel LFO (cycles): the
  # snare at 0 says "e" on 2 and "a" on 4, the kick a quarter cycle on
  # opens to "o" on the downbeat, the hats an eighth apart.
  FUNK_WOBBLE_PHASES = { kick: 0.25, snare: 0, closed_hat: 0.125, open_hat: 0.375 }.freeze

  # The vowel LFO of .funk_kit: a triangle every +rate+ (a Duration,
  # locked to the timeline), +phase+ cycles in.
  def self.funk_wobble_lfo(rate, phase: 0)
    lfo = rate.lfo.triangle
    phase == 0 ? lfo : lfo.with_phase(phase)
  end

  # The overdub percussion: shaker, rim, congas (+source+ as for
  # .funk_kit), highpassed at 180 Hz.
  def self.funk_perc(source, level: 1.2)
    tr808(source, only: [:maracas, :rimshot, :low_conga, :mid_conga], velocity_curve: :midi, maracas: { decay: 0.05 }, rimshot: { tune: 1700 }, low_conga: { tune: 190 }, mid_conga: { tune: 280 })
      .filter(:highpass, cutoff: 180) * level
  end

  # A round funk bass: sine body plus a lowpassed saw that opens with
  # velocity (up to +bite+ Hz above 160), short and punchy; ghost notes are
  # just thumps.
  def self.funk_bass_voice(midi, bite: 1400, level: 0.55, decay: 0.5)
    synth(midi, voices: 2) { |v|
      f = v.hz
      env = v.amp_env(0.003, decay, 0.55, 0.05)
      cut = v.filter_env(0.002, 0.18, 0.15, 0.05) * v.velocity * bite + 160
      ((f.sine * 0.8 + f.saw.lp4(cut, resonance: 0.25) * 0.55) * env)
    }.softclip(0.6, 0.95) * level
  end

  # FM electric piano: a 1:1 body pair whose index falls (+body+), a 14:1
  # tine bark for hard strikes (+tine+), auto-pan at +tremolo+ Hz.
  def self.funk_keys_voice(midi, level: 1, body: 0.25, tine: 0.18, tremolo: 4.5, decay: 3.0)
    synth(midi, voices: 8, retrigger: :string) { |v|
      body_mod = v.hz.sine.free * v.fm_env(0, 2.0, 0, 0.5) * body
      body_osc = v.hz.sine.free.pm(body_mod)
      tine_mod = v.hz.transpose(Math.log2(14).oct).sine.free * v.fm_env(0, 0.3, 0, 0.1) * v.velocity * tine
      tine_osc = v.hz.sine.free.pm(tine_mod)
      (body_osc + tine_osc * 0.6) * v.amp_env(0.002, decay, 0, 0.25) * 0.35
    }.softclip(0.8, 0.95).filter(:highpass, cutoff: 160).pan(tremolo.hz.lfo.at(0.35)) * level
  end

  # A clav-ish stab: a narrow pulse (+width+), highpassed and quick.
  def self.funk_clav_voice(midi, width: 0.2, cutoff: 3500, level: 0.6, decay: 0.12)
    synth(midi, voices: 4) { |v|
      v.hz.pulse(width).filter(:highpass, cutoff: 400).lp4(cutoff) * v.amp_env(0.001, decay, 0, 0.04) * level
    }
  end

  # The talkbox lead: a glided buzz (saw and narrow pulse) +octave+
  # octaves below the note, brightened (+air+, a highpassed copy added:
  # a talkbox wants a bright carrier), through narrow formants (+width+)
  # that open "u -> o -> a -> e" on every note (a filter envelope driving
  # the morph) and a little saturation, with a delayed vibrato and a
  # dotted-eighth echo (+echo+ wet).
  #
  # patches-2 (2026-10-13; maintainer: "Not talkboxy enough; needs maybe
  # an octave lower input with some more top end and more aggressive
  # formants"): before, the buzz was at the note, unbrightened, through
  # "o -> a -> e" formants at width 1.0 (`octave: 0, air: 0, width: 1.0,
  # vowels: [:o, :a, :e]` is close to it).
  #
  # +groove+ (0..1; 0 for none) moves the mouth with the groove as well as
  # with each note: a tempo-synced triangle every +groove_rate+ (an
  # eighth by default, locked to the timeline, so it lands on the beat)
  # sweeps the vowel morph +groove+ of the way across the vowels, and a
  # sine every bar slides the formants a semitone either way (shift), so
  # held notes say "wah-wah" in time and a phrase's notes open differently
  # depending on where they fall in the bar.  patches-3 (2026-10-13;
  # maintainer on Loop Church: "Talk box needs filter changes with the
  # groove"); before, only the note's envelope moved the vowels (groove:
  # 0).
  #
  # +vowel_rate+ (a Duration; 4 bars by default; nil for none) is a
  # slower triangle that carries most of the groove's vowel change (three
  # quarters of it), so the vowels drift across a phrase while the
  # +groove_rate+ eighths keep the mouth opening and closing: on each
  # eighth the mouth closes a little (a quarter of the vowel sweep) and
  # its formants drop up to 4 semitones times +groove+, a "wah" in time.
  # patches-4 (2026-10-13; maintainer: "Put the vowel change on a slower
  # lfo").  Fixed then too: the note's opening was a filter_env (a cutoff
  # multiplier from 1 up to 4), which held the vowel morph (0..1 across
  # +vowels+) at its last vowel, so from patches-2 to patches-3 every note
  # said "e" and only the formant shift moved (a one-bar sine of +groove+
  # semitones); `vowels: [:e]` is close to that sound.  patches-5
  # (2026-10-13; maintainer on vowel_rate 2 bars: "Try even slower"):
  # 4 bars by default (FUNK_TALKBOX_VOWEL_RATE; 2 bars before).
  def self.funk_talkbox_voice(midi, level: 1, echo: 0.22, glide: 0.045, octave: -1, air: 0.7, width: 0.45, vowels: [:u, :o, :a, :e], groove: 0.6, groove_rate: 1.n8, vowel_rate: FUNK_TALKBOX_VOWEL_RATE)
    synth(midi, voices: 1) { |v|
      f = v.hz.glide(glide, retrigger: 0).vibrato(5.2, depth: 0.25, delay: 0.25)
      buzz = f.transpose(12 * octave)
      src = buzz.saw * 0.6 + buzz.pulse(0.2) * 0.5
      src += src.filter(:highpass, cutoff: 1800, quality: 0.7) * air if air > 0
      # (the note's opening, 0..1 across the vowels; until 2026-10-13 this was a filter_env, a cutoff
      # multiplier of 1..4, which held the morph at its last vowel, "e")
      morph = v.env(0.06, 0.35, 0.55, 0.2, gm: false)
      shift = (v.number - 62) * 0.25
      unless groove == 0
        # (the mouth: a triangle closed on the beat, open between; the vowels: a slow triangle, lowest at the
        # phrase's start)
        open = v.lfo(groove_rate, shape: :triangle, unipolar: true, phase: 0.75)
        if vowel_rate
          drift = v.lfo(vowel_rate, shape: :triangle, unipolar: true, phase: 0.75)
          morph = morph * (1 - groove * 0.5) + drift * (groove * 0.75) + open * (groove * 0.25)
        else
          morph = morph * (1 - groove * 0.5) + open * groove
        end
        shift = shift + (open - 1) * (groove * 4)
      end
      mouth = src.formant(*vowels, morph: morph, shift: shift, width: width)
      (mouth * 2).softclip(0.6, 0.95) * v.amp_env(0.01, 0.4, 0.75, 0.12) * 1.05
    }.delay(1.n8.dotted, feedback: 0.25, wet: echo, dry: 1) * (0.75 * level)
  end

  # funk_talkbox_voice's vowel drift period (patches-5: 4 bars, was 2).
  FUNK_TALKBOX_VOWEL_RATE = 4.bars

  # A soft "ooh" choir: two saws a little apart per note through an alto
  # "u -> o" formant, slow attack, highpassed at 220 Hz.
  def self.funk_choir_voice(midi, level: 0.36, attack: 0.35, release: 0.8)
    synth(midi, voices: 4) { |v|
      f = v.hz.vibrato(4.6, depth: 0.12)
      (f.saw * 0.5 + f.transpose(0.07).saw * 0.5).formant(:u, :o, morph: 0.6, voice: :alto) *
        v.amp_env(attack, 1.0, 0.8, release) * level
    }.filter(:highpass, cutoff: 220)
  end

  # The audio looper: +sig+ plus a +length+ delay loop that +sig+ goes
  # into while +dub+ (the footswitch; 0 or 1, a number or a node such as a
  # knob) is up, keeping +keep+ (a number or a node) every pass.
  def self.funk_dub_loop(sig, dub: 1, keep: 0.82, length: 4.bars)
    sig + (sig * dub).delay(length, feedback: keep, wet: 1, dry: 0)
  end

  # The knobs each patch's preset has (library-instruments-1; see
  # bin/synths/dnb.rb's DNB_KNOBS): each patch's own values, given as
  # named Constants so --save makes them params.
  FUNK_KNOBS = {
    bass: { bite: 1400.0, decay: 0.5 },
    keys: { body: 0.25, decay: 3.0 },
    clav: { cutoff: 3500.0, decay: 0.12 },
    talkbox: { glide: 0.045, echo: 0.22 },
    choir: { dub: 0.0, keep: 0.82, attack: 0.35, release: 0.8 },
  }.freeze

  # The script's patches by name (see the header), with the patch's knobs
  # (FUNK_KNOBS, overridden by the script's options) as named Constants
  # (so --save makes them preset params).
  def self.funk_patch(midi, patch = :keys, **opts)
    k = (FUNK_KNOBS[patch] || {}).to_h { |name, v| [name, (opts[name] || v).to_f.constant.named(name.to_s)] }
    case patch
    when :beat then funk_kit(midi)
    when :perc then funk_perc(midi)
    when :bass then funk_bass_voice(midi, **k)
    when :keys then funk_keys_voice(midi, **k)
    when :clav then funk_clav_voice(midi, **k)
    when :talkbox then funk_talkbox_voice(midi, **k)
    when :choir then funk_dub_loop(funk_choir_voice(midi, attack: k[:attack], release: k[:release]), dub: k[:dub], keep: k[:keep])
    else raise ArgumentError, "Unknown patch #{patch.inspect}"
    end
  end

  # What each patch sounds like, for preset descriptions.
  FUNK_ABOUT = {
    beat: 'mouth drums: a short, dry TR-808 kit (kick, snare, hats; GM notes) half through a formant mouth',
    perc: 'shaker, rim, and congas (GM notes), highpassed',
    bass: 'a round funk bass: a sine body and a lowpassed saw opening with velocity; ghost notes are thumps',
    keys: 'an FM electric piano: a 1:1 body whose index falls, a tine bark for hard strikes, auto-pan tremolo',
    clav: 'a clav-ish stab: a narrow pulse, highpassed and quick',
    talkbox: 'a talkbox lead: a bright buzz an octave down through narrow formants opening on every note, delayed vibrato, a dotted-eighth echo',
    choir: 'a soft "ooh" choir (two saws through an alto formant) with an audio looper behind it (dub records, keep sets the feedback)',
    dub_loop: 'an audio looper: the input plus a 4-bar loop it records into while dub is up, keeping keep of it every pass',
  }.freeze

  # What a patch sounds like, for preset descriptions (--save writes it
  # into the document): +what+ is the patch (a Symbol) or a phrase.  Where
  # it came from is .funk_origin (the document's metadata).
  def self.funk_description(what)
    return "#{what}." unless what.is_a?(Symbol)
    about = FUNK_ABOUT[what]
    "Funk #{what}#{about && ": #{about}"}."
  end

  # Where the patches came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.funk_origin(_what = nil)
    'From bin/synths/funk.rb, first made by Tiko Marvell, a fictional funk / neo-soul live looper, ' \
      'for the set "Loop Church" (bin/songs/loop_church.rb) ' \
      'in the persona panel experiment of 2026-10-13 (research branch research-persona-looper).'
  end

  if main_script?(__FILE__)
    synth_script(
      description: ->(p) { funk_description(p.patch) },
      origin: method(:funk_origin),
      patch: [:keys, Symbol, '-p', 'Patch to play', [:beat, :perc, :bass, :keys, :clav, :talkbox, :choir]],
      dub: [nil, Float, '-d', 'Choir looper footswitch: 1 records into the loop (0)', 0.0..1.0],
      keep: [nil, Float, '-k', 'Choir looper feedback per pass 0..1 (0.82)', 0.0..0.99],
      bite: [nil, Float, 'Bass filter envelope depth in Hz above 160, times velocity (1400)', 0.0..8000.0],
      body: [nil, Float, 'Keys body FM index (0.25)', 0.0..2.0],
      cutoff: [nil, Float, 'Clav lowpass cutoff in Hz (3500)', 200.0..16000.0],
      glide: [nil, Float, 'Talkbox glide in seconds (0.045)', 0.0..0.5],
      echo: [nil, Float, 'Talkbox echo level 0..1 (0.22)', 0.0..1.0],
      attack: [nil, Float, 'Choir attack in seconds (0.35)', 0.001..8.0],
      decay: [nil, Float, 'Decay in seconds (bass 0.5, keys 3, clav 0.12)', 0.01..10.0],
      release: [nil, Float, 'Choir release in seconds (0.8)', 0.001..10.0],
    ) { |midi, p|
      funk_patch(midi, p.patch, **FUNK_KNOBS.values.flat_map(&:keys).uniq.to_h { |n| [n, p[n]] })
    }
  end
end

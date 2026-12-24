#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Studio voices: struck, plucked, bowed, and blown instruments built from modal resonators and filtered oscillators, and the retro synths that sit beside them.
#
# library-pack-1, pack E (2026-12-21; the maintainer: "build out the library
# instruments").  Each patch fills a role no other library instrument has,
# answers velocity with brightness as well as level, and gives the mod
# wheel or pressure something to do where a player would reach for it.
#
# How they are made:
#   - The strings (electric_grand, string_clav, harpsichord,
#     hammered_dulcimer) are modal banks (`resonate` with a mode list,
#     .studio_string): one decaying sine per partial, each partial's level set by where the string is struck
#     or picked up and each dying sooner than the one below.  The strike is
#     the note's trigger through a lowpass that velocity opens (a harder
#     hammer is a shorter, brighter one).  A short envelope on the key's
#     release is the damper.
#   - The bow, the brass, and the short strings are saws through a lowpass
#     that follows the playing, then a fixed EQ for the body.
#   - The synths are oscillators, a filter, and an envelope.
# All are dry (delay and reverb are effects to add), except the chip lead,
# whose second echoing channel is part of the sound.
#
# Usage:
#     bin/synths/studio_voices.rb -p electric_grand                 # live MIDI
#     bin/synths/studio_voices.rb -p brass_section song.mid brass.flac
#
# Snippets (bin/sound.rb):
#     bpm 100
#     play L.inst.electric_grand.(seq([C3, G3, E4], [A2, G3, C4], [F2, A3, C4], [G2, G3, B3]).n2)
#     track :strings, seq(D3, D3, A3, D3, F3, D3, E3, D3).n8.loop, :short_strings; turn :"strings/bite", 0 => 0.1, 4.bars => 1
#     bg :pulse, L.inst.tension_pulse.(seq(D2.n1, Bb1.n1).loop)     # hold a note: the sixteenths follow the tempo

require 'bundler/setup'
require 'mb-sound'

module MB::Sound
  # The modes of a string for GraphNode#resonate: +count+ partials, partial
  # n's level sin(n pi +point+) / n ** +slope+ (+point+: where along the
  # string it is struck, plucked, or picked up, 0..0.5, thinning the
  # partials with a node there), its decay share 1 / n ** +fade+, and its
  # pitch stretched by +stiff+ness (n sqrt(1 + stiff n^2), a piano string's
  # inharmonicity).  +slow+ adds each partial again, quieter by that factor
  # and ringing +slow_share+ times as long (a piano's two-stage decay);
  # +beat+ is how many of the lowest partials are doublets (a second string
  # a hair sharp: resonate's +beat:+).
  def self.studio_string(count, point:, slope: 1.0, stiff: 0.0, fade: 0.8, slow: nil, slow_share: 3.0, beat: nil)
    unit = Math.sqrt(1 + stiff)
    (1..count).flat_map { |n|
      ratio = n * Math.sqrt(1 + stiff * n * n) / unit
      amp = Math.sin(n * Math::PI * point) / n**slope
      share = n**-fade.to_f
      rows = [[ratio.round(5), amp.round(5), share.round(4), beat && n <= beat ? 1 : nil]]
      rows << [(ratio * 1.0004).round(5), (amp * slow).round(5), (share * slow_share).round(4), nil] if slow
      rows
    }
  end

  # An impulse of 1 as Notes +v+'s key comes up (a damper landing, a quill
  # dropping back past its string).
  def self.studio_key_up(v)
    (v.gate * -1).derivative(per: :sample).aclip(0, 1)
  end

  # A number from -1 to 1 for the key Notes +v+ plays, the same every time and
  # unlike its neighbors' (the fractional part of the key times +step+, an
  # irrational number), so each key of an instrument has a character of its
  # own.
  def self.studio_key_random(v, step)
    x = v.number * step
    (x - x.floor) * 2 - 1
  end

  # The modes of a soundboard, [Hz, level, seconds to -60 dB]: uneven steps
  # from 95 Hz to 3.4 kHz, the higher ones closer together and shorter.
  STUDIO_BOARD = Array.new(28) { |i|
    hz = 95.0 * 36**((i + 0.35 * Math.sin(i * 2.4)) / 27.0)
    [hz.round(1), ((i.even? ? 1 : -1) * (0.7 + 0.3 * Math.sin(i * 1.7))).round(3), (0.34 * (hz / 95.0)**-0.45).round(3)]
  }.freeze

  # +sig+ through a soundboard (STUDIO_BOARD): a fixed bank of short wooden
  # resonances, every note exciting its own mix of them; stereo, neighbors
  # on opposite sides.
  def self.studio_soundboard(sig)
    sides = STUDIO_BOARD.partition.with_index { |_, i| i % 4 < 2 }.map { |half|
      # (a mode driven by a signal at its pitch builds up over its ring time,
      # so each is scaled by it)
      modes = half.map { |hz, level, t60| [hz / 100, level * 13.8 / (t60 * 48_000) * 2, t60] }
      sig.resonate(modes, 100, decay: 1.0, normalize: false)
    }
    stereo(*sides)
  end

  # What a pickup hears of +x+, a reed or tine swinging about a point
  # +offset+ to the side of the pickup's center: the field there, 1 / (1 +
  # u^2) at u gaps from the center, less its value at rest, scaled so small
  # swings pass at their own level.  A swing shorter than +offset+ stays on
  # one slope of the field (nearly straight: clean); a longer one goes over
  # the top and down the other side, folding its peaks into octaves.
  #
  # (the difference from rest as a product, so no swing is no output: as one
  # level less the other, a source that ended left the resting level alone
  # for a moment, a step the coil heard as a click 30 dB over the notes)
  def self.studio_pickup(x, gap:, offset:)
    rest = offset / gap
    field = 1 / (((x + offset) / gap) ** 2 + 1)
    home = 1 / (rest * rest + 1)
    # (the 0.5 holds the gain down as offset nears 0, where only the octave is left)
    x * (x + offset * 2) * field * home * 1.5 / (gap * (rest * home * home * 2 + 0.5))
  end

  # A struck reed's or tine's voice in front of an electric pickup
  # (.studio_pickup): the bar's fundamental, and its +upper+ modes, which are
  # no harmonics of the note, at the clang knob's level.  +coil+: true to hear
  # how fast the field changes.
  STUDIO_ELECTRIC_BAR = ->(low, upper, coil:) {
    ->(v, k) {
      key = v.keytrack
      hit = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (key * 0.5 + v.velocity * 3 - 1.8)).aclip(100, 18000), quality: 0.6)
      # (a trigger is as high as its velocity; harder keys swing further
      # than in proportion, and low bars further than high ones.  The strike
      # is scaled, not the swing: a bar struck again while it rings would
      # jump, and so would one taken over by another key without the 3 ms
      # rise)
      force = hit * (v.velocity * 1.1 * 2 ** (key * -0.35))
      ring = k[:decay] * 2 ** (key * -0.5)
      bar = force.resonate(low, v.freq, decay: ring, normalize: false) + force.resonate(upper, v.freq, decay: ring, normalize: false) * k[:clang]
      heard = studio_pickup(bar * v.env(0.003, 0, 1, k[:release], gm: false).no_velocity, gap: k[:gap], offset: k[:offset])
      coil ? heard.derivative(per: :sample) * (48_000 / (2 * Math::PI)) / v.freq : heard
    }
  }

  # The knobs of the reed and the tine.
  STUDIO_ELECTRIC_KNOBS = ->(gap:, offset:, decay:, release:) {
    {
      gap: [gap, 0.3..2.0, 'Width of the pickup\'s field, in swings of a hard C4: narrow barks early, wide stays clean'],
      offset: [offset, 0.05..1.5, 'How far to the side of the pickup it rests: near 0 hollow and an octave up, further cleaner until a hard note reaches it'],
      clang: [0.125, 0.0..1.0, 'Level of the metal\'s own upper tones at the strike, which are out of tune with the note'],
      tone: [1800.0, 200.0..8000.0, 'Hammer hardness: the strike\'s lowpass in Hz at C4 and medium velocity'],
      decay: [decay, 0.2..12.0, 'Seconds it rings at C4'],
      release: [release, 0.02..4.0, 'Damper time in seconds'],
      tremolo: [0.0, 0.0..1.0, 'Tremolo depth (the mod wheel adds to it)'],
    }
  }

  # The patches: +:about+ (the preset's description), +:tags+, +:voices+,
  # +:retrigger+ (Synth's), +:level+ (the output gain), +:knobs+ ({ name =>
  # [default, range, description] }: the preset's params), +:build+, a Proc
  # of the voice (a Notes lane) and the knobs giving the voice's signal,
  # and +:out+, a Proc of the voices' sum, the knobs, and the player's
  # Notes (the wheel) giving the instrument's.
  STUDIO_VOICES = {
    electric_grand: {
      about: 'Electric grand: hammered strings with a pickup on each and no soundboard, a hard bright front over a long ' \
             'two-stage ring, clean until it is struck hard, with a stereo tremolo on a knob and the mod wheel',
      tags: %i[keys piano electric bright],
      voices: 10,
      retrigger: :string,
      level: 0.5,
      knobs: {
        tone: [1500.0, 200.0..8000.0, 'Hammer hardness: the strike\'s lowpass in Hz at C4 and medium velocity (harder notes open it)'],
        bark: [0.5, 0.0..1.0, 'Growl on hard notes (velocity over 0.7): octaves of the lowest partials, growing with the string\'s swing'],
        decay: [9.0, 0.3..20.0, 'Seconds the strings ring at C4 (longer below, shorter above)'],
        release: [0.18, 0.02..4.0, 'Damper time in seconds'],
        tremolo: [0.0, 0.0..1.0, 'Stereo tremolo depth'],
      },
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (key * 0.5 + v.velocity * 3.2 - 1.6)).aclip(100, 18000), quality: 0.6)
        strings = studio_string(20, point: 0.14, slope: 0.4, stiff: 0.0005, fade: 0.7, slow: 0.3)
        ring = hit.resonate(strings, v.freq, decay: k[:decay] * 2 ** (key * -0.45), normalize: false)
        frame = hit.resonate([[1, 0.22, 1], [2.31, 0.13, 0.6], [4.7, 0.07, 0.4]], 118, decay: 0.14, normalize: false)
        # (3 ms in: a voice another key takes over still rings, and would jump)
        x = (ring + frame) * v.env(0.003, 0, 1, k[:release], gm: false).no_velocity
        # (only the lowest partials are squared: all of a string's stretched ones
        # together would beat against each other's sums, a rough noise)
        hard = ((v.velocity - 0.7) * 3.4).aclip(0, 1)
        swing = x.filter(:lowpass, cutoff: v.freq * 2, quality: 0.7)
        x + swing * swing * ((k[:bark] + ((k[:bark] - 0.5).aclip(0, 1) ** 2) * 4) * hard * 2.5)
      },
      out: ->(sig, k, notes) {
        (sig * 0.3).filter(:highpass, cutoff: 45, quality: 0.7).peq(260.hz => [-3.db, 0.9], 1300.hz => [3.5.db, 0.8], 3600.hz => [2.db, 1.0])
          .softclip(3.0, 3.8) # (rounds only the strike of a full, hard chord, which peaked 11 dB over full scale)
          .stereo.balance(5.1.hz.lfo * ((k[:tremolo] + notes.cc(1)).aclip(0, 1) * 0.8))
      },
    },

    plate_reed: {
      about: 'Electric reed piano: a steel reed swinging through a slot in a charged plate; soft notes stay on one side and are ' \
             'round and clean, hard ones pass through and out the other side and bark; the mod wheel brings a tremolo',
      tags: %i[keys piano electric reed],
      voices: 8,
      retrigger: :string,
      level: 0.4,
      knobs: STUDIO_ELECTRIC_KNOBS.(gap: 0.9, offset: 0.35, decay: 5.0, release: 0.12),
      build: STUDIO_ELECTRIC_BAR.([[1, 1, 1]], [[6.27, 0.16, 0.12], [17.5, 0.06, 0.04]], coil: false),
      out: ->(sig, k, notes) {
        sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(900.hz => [3.db, 0.9]) * (1 - (k[:tremolo] + notes.cc(1)).aclip(0, 1) * (5.6.hz.lfo + 1) * 0.35)
      },
    },
    coil_tine: {
      about: 'Electric tine piano: a tine swinging across a magnet, its coil hearing how fast the field changes; round and ' \
             'bell-like when soft, glassy and barking when hard; the mod wheel sways it from side to side',
      tags: %i[keys piano electric tine],
      voices: 8,
      retrigger: :string,
      level: 0.4,
      knobs: STUDIO_ELECTRIC_KNOBS.(gap: 0.9, offset: 0.5, decay: 9.0, release: 0.25),
      build: STUDIO_ELECTRIC_BAR.([[1, 1, 1], [2.0, 0.05, 0.5]], [[7.1, 0.07, 0.1], [15.8, 0.03, 0.04]], coil: true),
      out: ->(sig, k, notes) {
        sig.filter(:highpass, cutoff: 45, quality: 0.7).stereo.balance(4.8.hz.lfo * ((k[:tremolo] + notes.cc(1)).aclip(0, 1) * 0.8))
      },
    },
    string_clav: {
      about: 'String clav: short struck strings under two pickups, damped the moment the key lifts with a small click; ' \
             'a wah that velocity opens on a knob and the mod wheel',
      tags: %i[keys electric percussive bright],
      voices: 8,
      retrigger: :string,
      level: 0.8,
      knobs: {
        pickup: [0.6, 0.0..1.0, 'Pickup: 0 the neck (round, hollow), 1 the bridge (thin, nasal)'],
        cutoff: [6500.0, 1000.0..16000.0, 'Lowpass cutoff in Hz'],
        wah: [0.0, 0.0..1.0, 'Envelope wah: 0 off, a little vocal and resonant, 1 deep and smooth (harder notes open it more)'],
        decay: [4.0, 0.1..10.0, 'Seconds the strings ring at C4 (short: the mute slider)'],
        drive: [1.5, 0.5..8.0, 'Preamp drive'],
        click: [0.5, 0.0..1.0, 'Level of the click as a key lifts'],
      },
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: 1800 * 2 ** (v.velocity * 3.2 + key * 0.3), quality: 0.7)
        d = k[:decay] * 2 ** (key * -0.45)
        neck = hit.resonate(studio_string(30, point: 0.27, slope: 0.15, stiff: 0.00012, fade: 0.55), v.freq, decay: d, normalize: false)
        bridge = hit.resonate(studio_string(30, point: 0.075, slope: -0.1, stiff: 0.00012, fade: 0.55), v.freq, decay: d, normalize: false)
        body = (neck * (1 - k[:pickup]) - bridge * k[:pickup]) * v.env(0, 0, 1, 0.045, gm: false).no_velocity
        lift = studio_key_up(v).resonate([[1, 0.5, 1], [1.73, 0.4, 0.7], [2.9, 0.25, 0.5]], 640, decay: 0.03, normalize: false) * k[:click]
        open = v.env(0.004, 0.32, 0.12, 0.06, gm: false)
        wah = (k[:wah] + v.mod).aclip(0, 1)
        cut = k[:cutoff] * 2 ** (wah * (open * 3.4 - 3.6))
        ((body + lift) * (k[:drive] * 0.16)).softclip(0.35, 0.95).lp4(cut.aclip(80, 18000), resonance: (wah * 4).aclip(0, 1) * (1 - wah * 0.75) * 0.62) * (k[:drive] ** -0.5) * 2 ** (wah * wah * 1.3) # (a closed wah was 8 dB quieter)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 110, quality: 0.7).peq(900.hz => [2.5.db, 1.0]) },
    },

    harpsichord: {
      about: 'Harpsichord: quills on two sets of strings a hair apart, partials fanned across the stereo field, an octave ' \
             'stop on a knob and the mod wheel, the wooden drop of the jacks as keys lift, and a soundboard under them; ' \
             'every key has a quill of its own and no two plucks are quite alike',
      tags: %i[keys plucked bright baroque],
      voices: 6,
      retrigger: :string,
      level: 0.16,
      knobs: {
        bright: [0.88, 0.0..1.0, 'Quill: 0 soft leather, 1 hard and glittering'],
        octave: [0.3, 0.0..1.0, 'Level of the set of strings an octave up'],
        decay: [6.0, 0.3..15.0, 'Seconds the strings ring at C4'],
        release: [0.09, 0.02..3.0, 'Damper time in seconds'],
        jack: [0.4, 0.0..1.0, 'Level of the jacks\' drop as keys lift'],
        vary: [0.7, 0.0..1.0, 'How much the quills differ: from key to key, and a little from pluck to pluck (0: all alike)'],
        board: [0.5, 0.0..1.0, 'Soundboard: how much of the strings goes through the wooden body'],
        width: [0.5, 0.0..1.0, 'Stereo spread of the partials'],
      },
      build: ->(v, k) {
        key = v.keytrack
        own = studio_key_random(v, 0.618034)
        chance = noise.sample_hold(v.trigger)
        touch = (own * 0.7 + chance * 0.6) * k[:vary]
        hit = v.trigger.filter(:lowpass, cutoff: 600 * 2 ** (k[:bright] * 3.66 + v.velocity * 1.4 + touch - 0.35), quality: 0.6) * (0.3 / (v.velocity + 0.3) + 0.35)
        # (each key's own share of bare click under the filtered one, which
        # tips its partials up or down; a filter for it cost more than it gave)
        hit += v.trigger * ((own * own * 1.4 - 0.5 - chance * 0.6) * k[:vary] * k[:bright] * 0.2)
        d = k[:decay] * 2 ** (key * -0.45)
        eight = hit.resonate(studio_string(36, point: 0.14, slope: 0.1, stiff: 0.00004, fade: 0.45, beat: 10), v.freq, decay: d, beat: 0.45, spread: k[:width], normalize: false)
        four = hit.resonate(studio_string(14, point: 0.17, slope: 0.2, stiff: 0.00005, fade: 0.45), v.freq * 1.9985, decay: d * 0.7, normalize: false) * ((k[:octave] + v.mod).aclip(0, 1) * 1.3)
        drop = studio_key_up(v).resonate([[1, 0.8, 1], [2.7, 0.5, 0.6], [6.1, 0.2, 0.4]], 175, decay: 0.09, normalize: false) * k[:jack]
        # (4 ms in, so the pluck is felt more than heard)
        gate = v.env(0.004, 0, 1, k[:release], gm: false).no_velocity
        eight * gate + (four * gate + drop)
      },
      out: ->(sig, k, _notes) {
        wood = studio_soundboard(sig.left + sig.right) * (k[:board] * 1.6)
        (sig * (1 - k[:board] * 0.3) + wood).filter(:highpass, cutoff: 70, quality: 0.7).peq(420.hz => [2.db, 1.2], 3000.hz => [3.db, 0.8])
      },
    },

    hammered_dulcimer: {
      about: 'Hammered dulcimer: light wooden hammers on courses of two strings that beat against each other and ring on ' \
             'after the key; the bounce knob or the mod wheel lets the hammer rebound, for rolls from single notes',
      tags: %i[hammered folk film ringing],
      voices: 10,
      retrigger: :ring,
      level: 0.2,
      knobs: {
        tone: [3500.0, 300.0..12000.0, 'Hammer hardness: the strike\'s lowpass in Hz (felt below 800, bare wood above; harder notes open it)'],
        bounce: [0.0, 0.0..0.9, 'Hammer rebounds: 0 one stroke, up a quick fading roll'],
        beat: [0.9, 0.0..4.0, 'Beating between a course\'s two strings in Hz'],
        decay: [7.0, 0.5..20.0, 'Seconds the strings ring at C4'],
        release: [2.5, 0.05..10.0, 'Ring after the key lifts, in seconds (short: a hand on the strings)'],
        width: [0.6, 0.0..1.0, 'Stereo spread of the two strings'],
      },
      build: ->(v, k) {
        key = v.keytrack
        # (ringdown: the banks share the note and end at different times)
        stroke = v.trigger.ringdown.filter(:lowpass, cutoff: (k[:tone] * 2 ** (v.velocity * 3 - 1.9 + key * 0.3)).aclip(100, 18000), quality: 0.6)
        bounce = (k[:bounce] + v.mod).aclip(0, 0.9)
        hit = stroke.delay(0.088, feedback: bounce * 0.8, dry: 1, wet: bounce, smooth: false)
        d = k[:decay] * 2 ** (key * -0.4)
        course = studio_string(15, point: 0.13, slope: 0.4, stiff: 0.0001, fade: 0.65)
        near = hit.resonate(course, v.freq, decay: d, normalize: false)
        far = hit.resonate(course, v.freq + k[:beat], decay: d, normalize: false)
        wood = hit.resonate([[1, 0.3, 1], [1.62, 0.22, 0.8], [2.45, 0.18, 0.6], [4.1, 0.12, 0.4]], 210, decay: 0.09, normalize: false)
        gate = v.env(0, 0, 1, k[:release], gm: false).no_velocity
        mid = ((near + far) * 0.5 + wood) * gate
        side = (near - far) * (k[:width] * 0.5) * gate
        stereo(mid + side, mid - side)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 80, quality: 0.7).peq(330.hz => [2.db, 1.0], 2800.hz => [2.5.db, 0.8]) },
    },


    brass_section: {
      about: 'Brass section: three horns a note, scooping into pitch and brightening as they ' \
             'blow; mellow and clean at rest; hard notes, the mod wheel, and aftertouch make them blare',
      tags: %i[orchestral film swell expressive],
      voices: 6,
      level: 0.5,
      knobs: {
        attack: [0.07, 0.005..3.0, 'Attack in seconds (long: a slow swell)'],
        blare: [0.4, 0.0..1.0, 'How far hard notes, the wheel, and aftertouch open the tone: 0 stays mellow, 1 blazing'],
        scoop: [0.4, 0.0..2.0, 'How far under the note each one starts, in semitones'],
        detune: [0.1, 0.0..0.5, 'Tuning spread between the players in semitones'],
        width: [0.5, 0.0..1.0, 'Stereo spread of the players'],
        release: [0.22, 0.03..4.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        blow = v.env(k[:attack], 0.45, 0.75, k[:release], gm: false).no_velocity
        # (the wheel and aftertouch swell: louder all the way, brighter faster
        # near the top, and never in one step)
        lean = (v.mod + v.aftertouch).aclip(0, 1).smooth(0.12)
        push = ((v.velocity - 0.75).aclip(0, 1) * 3 + lean * (lean * 0.7 + 0.3)).aclip(0, 1.3)
        breath = v.velocity * 0.8 + (v.velocity - 0.75).aclip(0, 1) * 1.5 + lean * 0.9
        lip = v.env(0, 0.09, 0, 0.05, gm: false).no_velocity * (k[:scoop] * -1)
        horns = v.hz.transpose(lip).vibrato(4.8, depth: v.env(0.7, 0, 1, 0.3, gm: false).no_velocity * 0.07).unison(3, detune: k[:detune], spread: k[:width], detune_mode: :interp).saw
        cut = 300 * 2 ** (v.keytrack * 0.5 + blow * (v.velocity * 2 + push * k[:blare] * 4.5 + 0.8))
        horns.lp4(cut.aclip(60, 14000), resonance: 0.05) * (blow * (breath * 0.7 + 0.25))
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(480.hz => [3.db, 1.2], 1250.hz => [4.db, 1.2], 2600.hz => [3.db, 1.2]).softclip(3.2, 5.0) }, # (only a full, hard chord reaches it)
    },

    short_strings: {
      about: 'Short strings: a section\'s quick bow strokes for driving patterns, a bite of rosin on the front and a woody ' \
             'body after it; harder notes start quicker and brighter, the length knob goes from ticks to long strokes',
      tags: %i[chord strings film orchestral percussive],
      voices: 8,
      level: 0.5,
      knobs: {
        attack: [0.012, 0.002..0.6, 'Attack in seconds at medium velocity'],
        touch: [0.7, 0.0..1.0, 'How much velocity plays the attack: soft notes slower, hard ones quicker (0: all alike)'],
        length: [0.8, 0.05..3.0, 'Seconds each stroke takes to fade'],
        bite: [0.5, 0.0..1.0, 'Attack: extra brightness and rosin in the first 50 ms'],
        tone: [3000.0, 200.0..12000.0, 'Lowpass cutoff in Hz at C4 and medium velocity (the mod wheel opens it)'],
        detune: [0.12, 0.0..0.5, 'Tuning spread between the players in semitones'],
        width: [0.6, 0.0..1.0, 'Stereo spread of the players'],
        release: [0.1, 0.02..1.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        players = v.hz.unison(4, detune: k[:detune], spread: k[:width], detune_mode: :interp).saw
        rise = (k[:attack] * 2 ** ((0.7 - v.velocity) * k[:touch] * 6)).aclip(0.001, 0.8)
        dig = v.env((rise * 0.35).aclip(0.001, 0.2), 0.06, 0, 0.03, gm: false).no_velocity
        stroke = v.env(rise, k[:length] * 2 ** (v.keytrack * -0.25), 0, k[:release], gm: false, curve: [-6, 12, 30])
        cut = k[:tone] * 2 ** (v.keytrack * 0.4 + v.velocity * 3 - 2.1 + v.mod * 1.5 + dig * (k[:bite] * 1.8))
        rosin = noise.filter(:bandpass, cutoff: 2400, quality: 0.7) * dig * k[:bite] * (v.velocity * 0.5)
        (players.filter(:lowpass, cutoff: cut.aclip(80, 15000), quality: 0.65) + rosin) * stroke
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(230.hz => [2.db, 2.0], 480.hz => [3.db, 2.0], 1400.hz => [-3.db, 1.2], 2800.hz => [4.db, 1.0]).softclip(0.5, 0.97) },
    },

    tension_pulse: {
      about: 'Tension pulse: hold a note and it throbs in sixteenths with the tempo, leaning on each beat, two saws and a ' \
             'low square through a resonant filter that drifts over four bars; the mod wheel opens it',
      tags: %i[bass film rhythmic tempo],
      voices: 4,
      level: 0.8,
      knobs: {
        cutoff: [480.0, 40.0..6000.0, 'Lowpass cutoff in Hz at C4 between the pulses'],
        reso: [0.12, 0.0..0.9, 'Resonance 0..1'],
        decay: [0.6, 0.1..1.0, 'Length of each pulse as a share of a sixteenth'],
        curve: [0.0, -1.0..1.0, 'Shape of each pulse\'s fall: -1 quick at first, 0 a straight line, 1 fat, holding on to the end'],
        accent: [0.5, 0.0..1.0, 'How much each beat stands out from the sixteenths after it'],
        drive: [2.0, 0.5..8.0, 'Drive into the filter and clipper'],
        width: [0.4, 0.0..1.0, 'How far the pulses alternate between the sides (the lows stay in the middle)'],
      },
      build: ->(v, k) {
        fall = v.lfo(1.n16, shape: :saw, sync: :free, unipolar: true, phase: 0.5)
        beat = 1 - v.lfo(1.n4, shape: :saw, sync: :free, unipolar: true, phase: 0.5)
        hit = ((1 - fall / k[:decay]).aclip(0, 1) ** (2 ** (k[:curve] * -1)) * (1 - k[:accent] + beat * beat * k[:accent])).smooth(0.003)
        osc = v.hz.saw.free + v.hz.transpose(0.09).saw.free + v.hz.transpose(-12).square.free * 0.8
        cut = k[:cutoff] * 2 ** (v.keytrack * 0.4 + hit * (v.velocity * 2.4 + 0.6) + v.lfo(4.n1, shape: :sine, sync: :free) * 0.6 + v.mod * 2.5)
        (osc * (k[:drive] * 0.3)).lp4(cut.aclip(30, 14000), resonance: k[:reso]).softclip(0.4, 0.95) * (k[:drive] ** -0.4) * 2 ** (v.keytrack * -0.5) * hit * v.env(0.01, 0, 1, 0.12, gm: false)
      },
      out: ->(sig, k, _notes) {
        x = (sig * 2).filter(:highpass, cutoff: 35, quality: 0.7).softclip(0.5, 0.95)
        side = x.filter(:highpass, cutoff: 200, quality: 0.7) * (1.n8.lfo.square * k[:width] * 0.6).smooth(0.004)
        stereo(x + side, x - side)
      },
    },

    neon_poly: {
      about: 'Neon poly: an eighties analog poly for stabs and wide chords, a saw and a drifting pulse with a sine under ' \
             'them, the filter snapping open and settling; harder notes open it further, the mod wheel holds it open',
      tags: %i[analog chord retro synthwave],
      voices: 8,
      level: 0.6,
      knobs: {
        cutoff: [700.0, 60.0..10000.0, 'Lowpass cutoff in Hz at C4 before the envelope'],
        reso: [0.2, 0.0..0.9, 'Resonance 0..1'],
        fenv: [2.6, 0.0..5.0, 'Filter envelope depth in octaves'],
        decay: [0.7, 0.05..5.0, 'Filter envelope decay in seconds'],
        attack: [0.006, 0.001..2.0, 'Attack in seconds'],
        release: [0.4, 0.02..5.0, 'Release in seconds'],
        chorus: [0.4, 0.0..1.0, 'Chorus mix'],
      },
      build: ->(v, k) {
        loose = drift(0.4, range: -0.03..0.03)
        width = v.lfo(0.55, shape: :triangle, sync: :random, depth: 0.28) + 0.5
        osc = v.hz.transpose(loose).saw + v.hz.transpose(loose * -1 + 0.08).pwm(width).square * 0.8 + v.hz.transpose(-12).sine * 0.35
        snap = v.env(k[:attack], k[:decay], 0.3, k[:release], gm: false).no_velocity
        cut = k[:cutoff] * 2 ** (v.keytrack * 0.5 + snap * k[:fenv] * (v.velocity * 1.1 + 0.2) + v.mod * 2 + v.aftertouch)
        (osc * 0.35).lp4(cut.aclip(40, 16000), resonance: k[:reso]) * v.env(k[:attack], 1.2, 0.75, k[:release], gm: false)
      },
      out: ->(sig, k, _notes) { sig.filter(:highpass, cutoff: 40, quality: 0.7).chorus(:juno1, mix: k[:chorus]) },
    },

    chip_lead: {
      about: 'Chip lead: a game console\'s pulse channel, its volume falling in fifteen steps, an octave flick on the front ' \
             'of each note, late vibrato (more on the mod wheel), and a second channel echoing it three sixteenths behind',
      tags: %i[lead game retro mono pulse],
      voices: 1,
      level: 0.5,
      knobs: {
        duty: [0.25, 0.06..0.5, 'Pulse width: 0.5 hollow, 0.25 bright, 0.06 thin'],
        flick: [12.0, -12.0..24.0, 'Semitones off the note for its first 30 ms (0 none, 12 an octave above)'],
        vibrato: [0.25, 0.0..1.0, 'Vibrato depth in semitones (it arrives after a third of a second)'],
        decay: [0.9, 0.03..5.0, 'Seconds the volume steps take to fall'],
        echo: [0.35, 0.0..0.8, 'Level of the echoing channel'],
        glide: [0.0, 0.0..0.5, 'Slide between overlapping notes in seconds'],
        even: [1.0, 0.0..1.0, 'The pulse\'s shape at the same tone and loudness, a switch: 1 its peaks evened out, kinder to clippers and mastering, 0 the plain lopsided pulse'],
      },
      build: ->(v, k) {
        front = (v.env(0, 0.034, 0, 0.001, gm: false, curve: :linear).no_velocity * 100).aclip(0, 1)
        depth = k[:vibrato] * v.env(0.35, 0, 1, 0.1, gm: false).no_velocity + v.mod * 0.5
        f = v.hz.glide(k[:glide], legato: true).transpose(front * k[:flick]).vibrato(6.5, depth: depth)
        steps = v.env(0.001, k[:decay], 0.35, 0.05, gm: false).aquantize(1.0 / 15).smooth(0.001)
        pulse = f.pwm(k[:duty] - (v.velocity - 0.75) * 0.1).square.free
        # (allpasses: they move the harmonics' phases, not their levels)
        spread = [1.5, 4, 10].reduce(pulse) { |x, n| x.filter(:allpass, cutoff: (v.freq * n).aclip(20, 20000), quality: 0.5) }
        # (one or the other: mixed, they cancel)
        even = k[:even].aquantize(1).smooth(0.01)
        (pulse * (1 - even) + spread * even) * steps
      },
      out: ->(sig, k, _notes) {
        sig.filter(:highpass, cutoff: 120, quality: 0.7).lp1(10000).delay(3.n16, feedback: k[:echo] * 0.6, dry: 1, wet: k[:echo])
      },
    },

  }.freeze

  # Studio voice +patch+ playing +midi+ (Notes, a Clip, a MIDI file, or a
  # Stream).  +knobs+ override the patch's (numbers, or nodes such as a
  # knob); each becomes a Constant named after it (a preset param when
  # saved).  +voices+ overrides the patch's polyphony.
  def self.studio_voice(midi, patch = :electric_grand, voices: nil, **knobs)
    s = STUDIO_VOICES.fetch(patch) { raise ArgumentError, "Unknown studio voice #{patch.inspect} (#{STUDIO_VOICES.keys.join(', ')})" }
    extra = knobs.keys - s[:knobs].keys
    raise ArgumentError, "Studio voice #{patch} has no knob #{extra.map(&:inspect).join(', ')} (#{s[:knobs].keys.join(', ')})" unless extra.empty?
    k = s[:knobs].to_h { |name, (default, _range, _description)|
      value = knobs[name].nil? ? default : knobs[name]
      [name, value.is_a?(Numeric) ? value.to_f.constant.named(name.to_s) : value]
    }
    # (one Notes for the voices and the wheel, so a saved document reads
    # both from any MIDI source it is given)
    notes = Notes.new(midi)
    out = synth(notes, voices: voices || s[:voices], retrigger: s[:retrigger] || :reuse) { |v| s[:build].call(v, k) }
    s[:out].call(out, k, notes) * s[:level]
  end

  # The description of +patch+ (the preset's).
  def self.studio_voices_description(patch)
    STUDIO_VOICES.fetch(patch)[:about]
  end

  # Where the voices came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.studio_voices_origin(_patch = nil)
    'From bin/synths/studio_voices.rb, library-pack-1 (pack E), 2026-12-21.'
  end

  if main_script?(__FILE__)
    knob_names = STUDIO_VOICES.values.flat_map { |s| s[:knobs].keys }.uniq
    synth_script(
      description: ->(p) { studio_voices_description(p.patch) },
      origin: method(:studio_voices_origin),
      patch: [:electric_grand, Symbol, '-p', 'Patch to play', STUDIO_VOICES.keys],
      voices: [nil, Integer, 'Voices (default: the patch\'s)', 1..16],
      **knob_names.to_h { |n|
        users = STUDIO_VOICES.select { |_, s| s[:knobs].key?(n) }
        lo = users.values.map { |s| s[:knobs][n][1].begin }.min
        hi = users.values.map { |s| s[:knobs][n][1].end }.max
        [n, [nil, Float, "#{users.values.first[:knobs][n][2]} (#{users.map { |name, s| "#{name} #{s[:knobs][n][0]}" }.join(', ')})", lo..hi]]
      },
    ) { |midi, p|
      s = STUDIO_VOICES.fetch(p.patch)
      bad = knob_names.reject { |n| p[n].nil? || s[:knobs].key?(n) }
      raise ScriptRunner::InputError, "#{p.patch} has no #{bad.map { |n| "--#{n.to_s.tr('_', '-')}" }.join(', ')} (its knobs: #{s[:knobs].keys.join(', ')})" unless bad.empty?
      studio_voice(midi, p.patch, voices: p.voices, **s[:knobs].keys.to_h { |n| [n, p[n]] })
    }
  end
end

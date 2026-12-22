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
#     hammered_dulcimer, pizzicato) and the thumb piano's tine are modal
#     banks (`resonate` with a mode list, .studio_string): one decaying sine
#     per partial, each partial's level set by where the string is struck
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

  # The patches: +:about+ (the preset's description), +:tags+, +:voices+,
  # +:retrigger+ (Synth's), +:level+ (the output gain), +:knobs+ ({ name =>
  # [default, range, description] }: the preset's params), +:build+, a Proc
  # of the voice (a Notes lane) and the knobs giving the voice's signal,
  # and +:out+, a Proc of the voices' sum, the knobs, and the player's
  # Notes (the wheel) giving the instrument's.
  STUDIO_VOICES = {
    electric_grand: {
      about: 'Electric grand: hammered strings with a pickup on each and no soundboard, a hard bright front over a long ' \
             'two-stage ring, growling when struck hard, with a stereo tremolo on a knob',
      tags: %i[keys piano electric bright],
      voices: 10,
      retrigger: :string,
      level: 0.5,
      knobs: {
        tone: [1500.0, 200.0..8000.0, 'Hammer hardness: the strike\'s lowpass in Hz at C4 and medium velocity (harder notes open it)'],
        bark: [0.5, 0.0..2.0, 'Pickup growl: even harmonics that grow with the level'],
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
        x = (ring + frame) * v.env(0, 0, 1, k[:release], gm: false).no_velocity
        x * (x * (k[:bark] * 0.4) + 1)
      },
      out: ->(sig, k, _notes) {
        (sig * 0.3).filter(:highpass, cutoff: 45, quality: 0.7).peq(260.hz => [-3.db, 0.9], 1300.hz => [3.5.db, 0.8], 3600.hz => [2.db, 1.0]).softclip(0.7, 0.97)
          .stereo.balance(5.1.hz.lfo * (k[:tremolo] * 0.8))
      },
    },

    string_clav: {
      about: 'String clav: short struck strings under two pickups, damped the moment the key lifts with a small click; ' \
             'a wah that velocity opens on a knob, and the mod wheel brightens it',
      tags: %i[keys electric percussive bright],
      voices: 8,
      retrigger: :string,
      level: 0.8,
      knobs: {
        pickup: [0.6, 0.0..1.0, 'Pickup: 0 the neck (round, hollow), 1 the bridge (thin, nasal)'],
        cutoff: [6500.0, 400.0..16000.0, 'Lowpass cutoff in Hz'],
        wah: [0.0, 0.0..1.0, 'Envelope wah: 0 off, 1 deep and resonant (harder notes open it more)'],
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
        cut = k[:cutoff] * 2 ** (open * k[:wah] * 3.4 - k[:wah] * 3.6 + v.mod * 1.5)
        ((body + lift) * (k[:drive] * 0.16)).softclip(0.35, 0.95).lp4(cut.aclip(80, 18000), resonance: k[:wah] * 0.62) * (k[:drive] ** -0.5)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 110, quality: 0.7).peq(900.hz => [2.5.db, 1.0]) },
    },

    harpsichord: {
      about: 'Harpsichord: quills on two sets of strings a hair apart, partials fanned across the stereo field, an octave ' \
             'stop on a knob, and the wooden drop of the jacks as keys lift; velocity shades it gently, as the plectrum hardly does',
      tags: %i[keys plucked bright baroque],
      voices: 8,
      retrigger: :string,
      level: 0.16,
      knobs: {
        bright: [0.6, 0.0..1.0, 'Quill: 0 soft leather, 1 hard and glittering'],
        octave: [0.3, 0.0..1.0, 'Level of the set of strings an octave up'],
        decay: [6.0, 0.3..15.0, 'Seconds the strings ring at C4'],
        release: [0.09, 0.02..3.0, 'Damper time in seconds'],
        jack: [0.4, 0.0..1.0, 'Level of the jacks\' drop as keys lift'],
        width: [0.5, 0.0..1.0, 'Stereo spread of the partials'],
      },
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: 1600 * 2 ** (k[:bright] * 3 + v.velocity * 1.4), quality: 0.6)
        d = k[:decay] * 2 ** (key * -0.45)
        eight = hit.resonate(studio_string(36, point: 0.14, slope: 0.1, stiff: 0.00004, fade: 0.45, beat: 10), v.freq, decay: d, beat: 0.45, spread: k[:width], normalize: false)
        four = hit.resonate(studio_string(18, point: 0.17, slope: 0.2, stiff: 0.00005, fade: 0.45), v.freq * 1.9985, decay: d * 0.7, normalize: false) * (k[:octave] * 1.3)
        drop = studio_key_up(v).resonate([[1, 0.8, 1], [2.7, 0.5, 0.6], [6.1, 0.2, 0.4]], 175, decay: 0.09, normalize: false) * k[:jack]
        gate = v.env(0, 0, 1, k[:release], gm: false).no_velocity * (0.3 / (v.velocity + 0.3) + 0.35)
        eight * gate + (four * gate + drop)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 70, quality: 0.7).peq(420.hz => [2.db, 1.2], 3000.hz => [3.db, 0.8]) },
    },

    hammered_dulcimer: {
      about: 'Hammered dulcimer: light wooden hammers on courses of two strings that beat against each other and ring on ' \
             'after the key; the bounce knob lets the hammer rebound, for rolls from single notes',
      tags: %i[struck folk film ringing],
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
        stroke = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (v.velocity * 3 - 1.9 + key * 0.3)).aclip(100, 18000), quality: 0.6)
        hit = stroke.delay(0.088, feedback: k[:bounce] * 0.8, dry: 1, wet: k[:bounce], smooth: false)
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

    thumb_piano: {
      about: 'Thumb piano: plucked steel tongues on a wooden box, a round note under a quick glassy overtone; the buzz knob ' \
             'rattles shells on the box as notes ring, and the mod wheel waves a hand over the sound hole',
      tags: %i[keys plucked mellow],
      voices: 10,
      retrigger: :ring,
      level: 0.5,
      knobs: {
        tone: [1500.0, 200.0..8000.0, 'Thumbnail: the pluck\'s lowpass in Hz at medium velocity (harder notes open it)'],
        buzz: [0.2, 0.0..1.0, 'Level of the rattle that follows loud notes'],
        knock: [0.5, 0.0..1.0, 'Level of the box\'s knock'],
        decay: [3.0, 0.1..10.0, 'Seconds the tongues ring at C4'],
        release: [1.2, 0.03..6.0, 'Ring after the key lifts, in seconds'],
        wobble: [0.0, 0.0..1.0, 'Hand over the sound hole: depth of a slow wah (the mod wheel adds to it)'],
      },
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (v.velocity * 4 - 2 + key * 0.5)).aclip(100, 18000), quality: 0.6)
        tine = hit.resonate([[1, 1, 1], [2.0, 0.12, 0.5], [5.42, 0.6, 0.18], [14.9, 0.4, 0.07]], v.freq, decay: k[:decay] * 2 ** (key * -0.5), normalize: false)
        box = hit.resonate([[1, 0.8, 1], [1.9, 0.56, 0.7], [3.3, 0.32, 0.5]], 190, decay: 0.08, normalize: false) * k[:knock]
        rattle = (tine * 6).softclip(0.2, 1.0).filter(:highpass, cutoff: 2600, quality: 0.8) * tine.aabs * k[:buzz] * 1.6
        (tine + box + rattle) * v.env(0, 0, 1, k[:release], gm: false).no_velocity
      },
      out: ->(sig, k, notes) {
        swing = (4.4.hz.lfo - 1) * (k[:wobble] + notes.cc(1)).aclip(0, 1)
        sig.filter(:highpass, cutoff: 60, quality: 0.7).lp1(9000 * 2 ** (swing * 1.8)) * (swing * 0.3 + 1)
      },
    },

    solo_cello: {
      about: 'Solo cello: one bowed string through a wooden body, gliding between overlapping notes, its vibrato arriving ' \
             'late; velocity is bow weight, aftertouch digs in, and the mod wheel adds vibrato',
      tags: %i[strings bowed lead mono expressive],
      voices: 1,
      level: 0.33,
      knobs: {
        attack: [0.08, 0.01..2.0, 'Bow attack in seconds'],
        bow: [0.45, 0.0..1.0, 'Bow weight: 0 a dark flautando, 1 bright and gritty'],
        vibrato: [0.22, 0.0..0.8, 'Vibrato depth in semitones (it arrives over the first second of a note)'],
        air: [0.35, 0.0..1.0, 'Rosin: noise as the string slips, strongest at the start of a stroke'],
        glide: [0.07, 0.0..0.6, 'Slide between overlapping notes in seconds'],
        release: [0.2, 0.03..3.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        depth = k[:vibrato] * v.env(0.9, 0, 1, 0.3, gm: false).no_velocity + v.mod * 0.3
        f = v.hz.glide(k[:glide], legato: true).transpose(drift(1.3, range: -0.03..0.03)).vibrato(5.4, depth: depth)
        stroke = v.env(k[:attack], 0.5, 0.88, k[:release], gm: false).no_velocity.legato
        weight = k[:bow] * 2.4 + v.velocity * 2.2 + v.aftertouch * 1.6 - 0.8
        cut = 620 * 2 ** (v.keytrack * 0.5 + weight * v.env(k[:attack] * 1.4, 0.7, 0.75, 0.3, gm: false).no_velocity.legato)
        string = f.saw.free
        slip = (string * 0.5 + 0.5) ** 6
        rosin = noise.filter(:bandpass, cutoff: 2600, quality: 0.6) * slip * k[:air] * (v.env(0.002, 0.11, 0.14, 0.08, gm: false).no_velocity * 2.2)
        (string.filter(:lowpass, cutoff: cut.aclip(80, 14000), quality: 0.65) + rosin) * stroke * (v.velocity * 0.6 + 0.4)
      },
      out: ->(sig, _k, _notes) {
        sig.filter(:highpass, cutoff: 65, quality: 0.8).peq(105.hz => [3.db, 2.5], 220.hz => [4.db, 3.0], 410.hz => [3.db, 3.0], 700.hz => [3.db, 2.0], 1300.hz => [-5.db, 1.2], 2600.hz => [6.db, 1.0])
      },
    },

    brass_section: {
      about: 'Brass section: three horns a note, each with its own vibrato, scooping into pitch and brightening as they ' \
             'blow; soft notes are mellow, hard ones blare, and the mod wheel or aftertouch swells a held chord',
      tags: %i[orchestral film swell expressive],
      voices: 6,
      level: 0.5,
      knobs: {
        attack: [0.07, 0.005..3.0, 'Attack in seconds (long: a slow swell)'],
        blare: [0.4, 0.0..1.0, 'Brightness of the full tone: 0 muted, 1 blazing'],
        scoop: [0.4, 0.0..2.0, 'How far under the note each one starts, in semitones'],
        detune: [0.1, 0.0..0.5, 'Tuning spread between the players in semitones'],
        width: [0.5, 0.0..1.0, 'Stereo spread of the players'],
        release: [0.22, 0.03..4.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        blow = v.env(k[:attack], 0.45, 0.75, k[:release], gm: false).no_velocity
        breath = (v.velocity * 0.8 + v.mod * 0.8 + v.aftertouch * 0.6).aclip(0, 1.4)
        lip = v.env(0, 0.09, 0, 0.05, gm: false).no_velocity * (k[:scoop] * -1)
        horns = v.hz.transpose(lip).unison(3, detune: k[:detune], spread: k[:width], detune_mode: :interp) { |p, _i| p.vibrato(4.2..5.6, depth: 0.05).saw }
        cut = 300 * 2 ** (v.keytrack * 0.5 + blow * (k[:blare] * 2.4 + breath * 3.4 + 0.3))
        horns.lp4(cut.aclip(60, 14000), resonance: 0.12) * (blow * (breath * 0.7 + 0.25))
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(480.hz => [3.db, 1.2], 1250.hz => [4.db, 1.2], 2600.hz => [3.db, 1.2]).softclip(0.6, 0.97) },
    },

    short_strings: {
      about: 'Short strings: a section\'s quick bow strokes for driving patterns, a bite of rosin on the front and a woody ' \
             'body after it; harder notes are brighter, the length knob goes from ticks to long strokes',
      tags: %i[strings film orchestral percussive],
      voices: 8,
      level: 0.5,
      knobs: {
        length: [0.8, 0.05..3.0, 'Seconds each stroke takes to fade'],
        bite: [0.5, 0.0..1.0, 'Attack: extra brightness and rosin in the first 50 ms'],
        tone: [3000.0, 200.0..12000.0, 'Lowpass cutoff in Hz at C4 and medium velocity (the mod wheel opens it)'],
        detune: [0.12, 0.0..0.5, 'Tuning spread between the players in semitones'],
        width: [0.6, 0.0..1.0, 'Stereo spread of the players'],
        release: [0.1, 0.02..1.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        players = v.hz.unison(4, detune: k[:detune], spread: k[:width], detune_mode: :interp).saw
        dig = v.env(0.004, 0.06, 0, 0.03, gm: false).no_velocity
        stroke = v.env(0.012, k[:length] * 2 ** (v.keytrack * -0.25), 0, k[:release], gm: false)
        cut = k[:tone] * 2 ** (v.keytrack * 0.4 + v.velocity * 3 - 2.1 + v.mod * 1.5 + dig * (k[:bite] * 1.8))
        rosin = noise.filter(:bandpass, cutoff: 2400, quality: 0.7) * dig * k[:bite] * (v.velocity * 0.5)
        (players.filter(:lowpass, cutoff: cut.aclip(80, 15000), quality: 0.65) + rosin) * stroke
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(230.hz => [2.db, 2.0], 480.hz => [3.db, 2.0], 1400.hz => [-3.db, 1.2], 2800.hz => [4.db, 1.0]) },
    },

    pizzicato: {
      about: 'Pizzicato: a string section plucked together, a soft finger front and a short woody ring; the players knob ' \
             'pulls them apart in time, harder notes snap',
      tags: %i[strings plucked film orchestral],
      voices: 8,
      retrigger: :string,
      level: 0.3,
      knobs: {
        tone: [1500.0, 200.0..8000.0, 'Finger: the pluck\'s lowpass in Hz at medium velocity (harder notes open it)'],
        decay: [1.4, 0.1..5.0, 'Seconds the strings ring at C4'],
        players: [0.4, 0.0..1.0, 'How far apart the players pluck (0 together, 1 about 30 ms)'],
        snap: [0.3, 0.0..1.0, 'Level of the string\'s snap on hard notes'],
        width: [0.6, 0.0..1.0, 'Stereo spread of the players'],
        release: [0.3, 0.03..2.0, 'Ring after the key lifts, in seconds'],
      },
      build: ->(v, k) {
        key = v.keytrack
        hit = v.trigger.filter(:lowpass, cutoff: (k[:tone] * 2 ** (v.velocity * 3.4 - 1.7 + key * 0.4)).aclip(100, 16000), quality: 0.6)
        modes = studio_string(12, point: 0.2, slope: 0.6, stiff: 0.00008, fade: 1.0)
        d = k[:decay] * 2 ** (key * -0.5)
        first = hit.resonate(modes, v.freq, decay: d, normalize: false)
        rest = hit.delay(k[:players] * 0.03 + 0.0005, smooth: false).resonate(modes, v.freq * 1.0035, decay: d, normalize: false)
        wood = hit.resonate([[1, 0.35, 1], [2.05, 0.25, 0.7], [9.3, 0.0, 0.1]], 165, decay: 0.1, normalize: false)
        snap = v.trigger.resonate([[1, 0.4, 1], [1.7, 0.3, 0.8], [2.6, 0.25, 0.6]], 1500, decay: 0.02, normalize: false) * (k[:snap] * v.velocity)
        gate = v.env(0, 0, 1, k[:release], gm: false).no_velocity
        mid = ((first + rest) * 0.6 + wood + snap) * gate
        side = (first - rest) * (k[:width] * 0.4) * gate
        stereo(mid + side, mid - side)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 60, quality: 0.7).peq(230.hz => [2.db, 1.5], 480.hz => [2.db, 1.5]) },
    },

    tension_pulse: {
      about: 'Tension pulse: hold a note and it throbs in sixteenths with the tempo, leaning on each beat, two saws and a ' \
             'low square through a resonant filter that drifts over four bars; the mod wheel opens it',
      tags: %i[film rhythmic low tempo],
      voices: 4,
      level: 0.8,
      knobs: {
        cutoff: [320.0, 40.0..6000.0, 'Lowpass cutoff in Hz at C4 between the pulses'],
        reso: [0.3, 0.0..0.9, 'Resonance 0..1'],
        decay: [0.6, 0.1..1.0, 'Length of each pulse as a share of a sixteenth'],
        accent: [0.5, 0.0..1.0, 'How much each beat stands out from the sixteenths after it'],
        drive: [2.0, 0.5..8.0, 'Drive into the filter and clipper'],
        width: [0.4, 0.0..1.0, 'How far the pulses alternate between the sides (the lows stay in the middle)'],
      },
      build: ->(v, k) {
        fall = v.lfo(1.n16, shape: :saw, sync: :free, unipolar: true, phase: 0.5)
        beat = 1 - v.lfo(1.n4, shape: :saw, sync: :free, unipolar: true, phase: 0.5)
        hit = ((1 - fall / k[:decay]).aclip(0, 1) ** 1.6 * (1 - k[:accent] + beat * beat * k[:accent])).smooth(0.003)
        osc = v.hz.saw.free + v.hz.transpose(0.09).saw.free + v.hz.transpose(-12).square.free * 0.8
        cut = k[:cutoff] * 2 ** (v.keytrack * 0.4 + hit * (v.velocity * 2.4 + 0.6) + v.lfo(4.n1, shape: :sine, sync: :free) * 0.6 + v.mod * 2.5)
        (osc * (k[:drive] * 0.3)).lp4(cut.aclip(30, 14000), resonance: k[:reso]).softclip(0.4, 0.95) * (k[:drive] ** -0.4) * hit * v.env(0.01, 0, 1, 0.12, gm: false)
      },
      out: ->(sig, k, _notes) {
        x = sig.filter(:highpass, cutoff: 35, quality: 0.7)
        side = x.filter(:highpass, cutoff: 200, quality: 0.7) * (1.n8.lfo.square * k[:width] * 0.6).smooth(0.004)
        stereo(x + side, x - side)
      },
    },

    neon_poly: {
      about: 'Neon poly: an eighties analog poly for stabs and wide chords, a saw and a drifting pulse with a sine under ' \
             'them, the filter snapping open and settling; harder notes open it further, the mod wheel holds it open',
      tags: %i[analog chords retro synthwave],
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

    neon_lead: {
      about: 'Neon lead: a singing retro lead, a saw and a pulse with a saw an octave up, sliding between overlapping notes, ' \
             'its vibrato arriving late; the mod wheel adds vibrato and aftertouch opens the filter',
      tags: %i[lead analog retro mono synthwave],
      voices: 1,
      level: 0.5,
      knobs: {
        cutoff: [1500.0, 100.0..12000.0, 'Lowpass cutoff in Hz at C4 and medium velocity'],
        reso: [0.25, 0.0..0.9, 'Resonance 0..1'],
        octave: [0.45, 0.0..1.0, 'Level of the saw an octave up'],
        glide: [0.07, 0.0..0.6, 'Slide between overlapping notes in seconds'],
        vibrato: [0.18, 0.0..0.8, 'Vibrato depth in semitones (it arrives over the first second of a note)'],
        drive: [1.5, 0.5..8.0, 'Drive into the filter and clipper'],
        release: [0.25, 0.02..3.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        depth = k[:vibrato] * v.env(0.8, 0, 1, 0.3, gm: false).no_velocity + v.mod * 0.4
        f = v.hz.glide(k[:glide], legato: true).vibrato(5.6, depth: depth)
        width = v.lfo(0.7, shape: :triangle, sync: :free, depth: 0.14) + 0.36
        osc = f.saw.free + f.transpose(0.1).pwm(width).square.free * 0.8 + f.transpose(12.07).saw.free * (k[:octave] * 0.7)
        cut = k[:cutoff] * 2 ** (v.keytrack * 0.5 + v.env(0.004, 0.55, 0.45, 0.3, gm: false).no_velocity * 1.6 + v.velocity * 2.2 - 1.9 + v.aftertouch * 1.5)
        x = (osc * (k[:drive] * 0.32)).lp4(cut.aclip(60, 16000), resonance: k[:reso]).softclip(0.45, 0.95) * (k[:drive] ** -0.45)
        x * v.env(0.005, 0.4, 0.85, k[:release], gm: false).legato
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 90, quality: 0.7) },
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
      },
      build: ->(v, k) {
        front = (v.env(0, 0.034, 0, 0.001, gm: false, curve: :linear).no_velocity * 100).aclip(0, 1)
        depth = k[:vibrato] * v.env(0.35, 0, 1, 0.1, gm: false).no_velocity + v.mod * 0.5
        f = v.hz.glide(k[:glide], legato: true).transpose(front * k[:flick]).vibrato(6.5, depth: depth)
        steps = v.env(0.001, k[:decay], 0.35, 0.05, gm: false).aquantize(1.0 / 15).smooth(0.001)
        f.pwm(k[:duty] - (v.velocity - 0.75) * 0.1).square.free * steps
      },
      out: ->(sig, k, _notes) {
        sig.filter(:highpass, cutoff: 120, quality: 0.7).lp1(10000).delay(3.n16, feedback: k[:echo] * 0.6, dry: 1, wet: k[:echo])
      },
    },

    chant_lead: {
      about: 'Chant lead: a sung syllable on every note, opening from oo toward the vowel on the mouth knob (wah, weh, ' \
             'wee), scooping up into pitch; size makes the singer smaller or larger, harder notes open wider',
      tags: %i[lead vocal formant syllable],
      voices: 4,
      level: 0.4,
      knobs: {
        mouth: [0.5, 0.0..1.0, 'Vowel each note opens to: 0 oo, 0.25 oh, 0.5 ah, 0.75 eh, 1 ee'],
        speed: [0.09, 0.02..1.5, 'Seconds the mouth takes to open'],
        size: [0.0, -7.0..7.0, 'Formants up or down in semitones: down a larger singer, up a smaller one'],
        scoop: [1.5, 0.0..7.0, 'How far under the note each one starts, in semitones'],
        breath: [0.25, 0.0..1.0, 'Breath on the front of each note'],
        release: [0.12, 0.02..2.0, 'Release in seconds'],
      },
      build: ->(v, k) {
        depth = v.env(0.6, 0, 1, 0.1, gm: false).no_velocity * 0.12 + v.mod * 0.4
        slide = v.env(0, 0.11, 0, 0.05, gm: false).no_velocity * (k[:scoop] * -1)
        f = v.hz.transpose(slide).vibrato(5.5, depth: depth)
        open = v.env(k[:speed], 0.6, 0.8, k[:release], gm: false).no_velocity * (v.velocity * 0.5 + 0.55)
        puff = v.env(0.002, 0.09, 0.2, 0.05, gm: false).no_velocity
        cords = f.saw * 0.6 + f.pulse(0.14) * 0.5 + noise.filter(:bandpass, cutoff: 3000, quality: 0.5) * k[:breath] * puff
        cords.formant(:u, :o, :a, :e, :i, voice: :alto, morph: (k[:mouth] * open).aclip(0, 1), shift: k[:size] + v.keytrack * 2) * v.env(0.012, 0.35, 0.8, k[:release], gm: false)
      },
      out: ->(sig, _k, _notes) { sig.filter(:highpass, cutoff: 130, quality: 0.7).compress(threshold: -14.db, ratio: 3, attack: 0.008, release: 0.12, makeup: 0.db) },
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
    notes = midi.is_a?(Notes) ? midi : (midi.is_a?(Sequence::Clip) ? midi.notes : Notes.new(midi))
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

#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# 90s atmospheric jungle patches (a sliced-break sampler, sub, Reese,
# electric piano keys, string pad, flute, ride and shaker), playable from MIDI.
#
# Where they came from: the persona panel experiment of 2026-10-13
# (research branch research-persona-jungle, research/persona-panel/jungle/),
# in which a fictional persona, Nev Ashdown (a 90s atmospheric jungle
# producer recording as Skylark Junction), wrote the song "Memory Card"
# (bin/songs/memory_card.rb) with the public API.  The patches moved here so
# they can be played, reused, and saved as presets, named for the genre
# (patches-2, 2026-10-13).
#
# Patches (-p):
#   breaks  the sampler: a two-bar funk break "record" pressed from a
#           tuned-up tr808 bounced at 138.75 BPM (.jungle_record, a Sample),
#           at 12 bits, cut into sixteenths with 11 named slices on
#           11-semitone key zones (.jungle_sampler, a Sampler::Instrument;
#           sampler-1, 2026-10-13: was sample-mode Wavetables), one voice
#           (each slice cuts the last), a 13 kHz output filter, a touch of
#           sample-rate grit, a lowpass at --cutoff, tape softclip.  The
#           in-tempo key of each slice (3 semitones above its root, so the
#           record plays at 165 BPM) is .jungle_slice_keys: k (kick) Fs-1,
#           h (hat) F0, s (snare) E1, sk Ds2, g (ghost) D3, kk Cs4 (a
#           kick on the "and" of 3), s2 C5, k2 B5, s3 As6, full (the whole
#           record) A7, rev (a reversed snare) Gs8; each zone reaches 4
#           semitones below and 6 above its key (slower and lower, faster
#           and higher)
#   sub     a sine with a little 2nd harmonic, gliding between legato notes
#   reese   two saws 16 cents apart and an octave sine, a lowpass breathing
#           on a 2-bar LFO, warm softclip
#   keys    the tine piano (bin/synths/electric_pianos.rb) with a
#           stereo tremolo, in a hall (piano: :fm for the persona's own
#           phase-modulated keys)
#   pad     five saws per note, slow attack, Juno chorus, hall
#   flute   triangle and sine with bandpassed breath, delayed vibrato, a
#           dotted-eighth echo (--echo) and a hall
#   perc    the ride, shaker, and crash kit (tr808, GM note map)
#
# Every patch is one method taking a MIDI source (Notes, Clip, MIDI file, or
# Stream) and its knobs as keywords: jungle_breaks_voice(midi, cutoff:),
# jungle_sub_voice, jungle_reese_voice, jungle_keys_voice, jungle_pad_voice,
# jungle_flute_voice(midi, send:), jungle_perc.  Each is also a preset
# (presets/jungle_*.mbg.rb; the breaks are a bundle holding the slices):
# `preset :jungle_keys, midi: midi`.  The voices' +level:+ nil leaves out
# their final gain, for a track whose fader carries it (track(..., level:),
# as bin/songs/memory_card.rb does).
#
# Usage:
#     bin/synths/jungle.rb                          # live MIDI, the keys
#     bin/synths/jungle.rb -p breaks -c 2500 song.mid breaks.flac
#     bin/synths/jungle.rb -p flute -e 0.6 song.mid flute.flac
#
# Snippets (bin/sound.rb, after `load 'bin/synths/jungle.rb'`):
#     bpm 165
#     k = jungle_slice_keys
#     amen = seq(k[:k], T, k[:h], k[:g], k[:sk], T, T, T, k[:h], T, k[:kk], T, k[:s2], T, T, T).n16.loop
#     bg :breaks, jungle_breaks_voice(amen)
#     swap :breaks, amen.transpose(2)                            # chops pitched up a tone
#     brk = jungle_slices_of                                     # or chop the slices directly (slice and pitch apart):
#     bg :breaks, jungle_breaks_voice(brk.chop(:k, T, :h, :g, [:s, 2], T, brk[:s].rev, :kk).loop.transpose(3), map: brk.instrument)
#     bg :keys, jungle_keys_voice(seq([C3, E3, F3, A3].map(&:n2).reduce(:&), R.n2).loop)
#     bg :sub, jungle_sub_voice(seq(D2.n2.d, D2.n8, C2.n8, D2.n1).loop)

require 'bundler/setup'
require 'mb-sound'
require_relative 'electric_pianos'

module MB::Sound
  # The sampler's slices: { name => [first 16th of the record, length in
  # 16ths, reversed?] }, in key-zone order.
  def self.jungle_slices
    {
      k:    [0, 2],        # kick
      h:    [2, 2],        # hat
      s:    [4, 2],        # snare
      sk:   [4, 4],        # snare, ghost kick, ghost snare
      g:    [7, 1],        # ghost snare
      kk:   [10, 2],       # kick on the "and" of 3
      s2:   [12, 4],       # snare, open hat, ghost
      k2:   [16, 4],       # double kick with a ghost between
      s3:   [20, 4],       # snare with open hat
      full: [0, 32],       # the whole record
      rev:  [12, 4, true], # the snare and its tail, backwards
    }
  end

  # The in-tempo Note for each slice ({ Symbol => Note }): each slice's
  # key zone is +zone+ semitones wide from note 2 up, its sample root one
  # semitone above the zone's start, and the key that plays it
  # +transpose+ semitones above the root (3: the record's 138.75 BPM lands
  # on 165).
  def self.jungle_slice_keys(zone: 11, transpose: 3)
    jungle_slices.keys.each_with_index.to_h { |name, i| [name, Note.new(2 + i * zone + 1 + transpose)] }
  end

  # Presses the record: two bars of a funk break (+rows+ of 16ths; digits
  # are ghost-note velocities) on a tuned-up TR-808 kit bounced at +bpm+
  # (a private tempo, so the session's is untouched), through a small room
  # and a tape-ish softclip.  Returns a mono Sample (with its tempo, so
  # `rec.at(7.n16)` counts the record's sixteenths).
  def self.jungle_record(
    bpm: 165 / 2 ** (3 / 12.0), seed: 165,
    rows: {
      kick:     'X.....x...X.....|X.x.......X..x..',
      # (ghosts at 1: velocity 1/3, as the 3s pressed the shipped record
      # before grid digits became sqrt(d / 9); fixes-21)
      snare:    '....X..1.1..X..1|.1..X..1....X.1.',
      hat:      'x.x.x.x.x.xxx.x.|x.x.x.x.x.x.x.xx',
      open_hat: '..............x.|......x.........',
    }
  )
    bounce(2.bars, bpm: bpm, name: 'jungle_record') {
      tr808(
        grid(16, **rows),
        kick: { tune: 58, decay: 0.32, tone: 0.65, level: 1.0 },
        snare: { tune: 205, decay: 0.16, tone: 0.7, snappy: 0.75, level: 1.0 },
        closed_hat: { decay: 0.045, tone: 0.75, level: 0.3 },
        open_hat: { decay: 0.25, tone: 0.7, level: 0.3 }, accent: 8.db, velocity_curve: :grid, seed: seed
      ).reverb(:room, mix: 0.18, **GraphNode::Reverb::OldLevels.tuned(:room)).softclip(0.5, 0.95)
    }
  end

  # The record at +bits+ (12, like the S950), cut into its 32 sixteenths,
  # with the names of .jungle_slices for its runs (a Sample::Slices; each
  # slice fades out over 2 ms).  `jungle_slices_of.chop(:k, T, :s, ...)`
  # writes chops for it directly, slice and pitch apart.
  def self.jungle_slices_of(record = nil, bpm: 165 / 2 ** (3 / 12.0), bits: 12)
    record ||= jungle_record(bpm: bpm)
    record = record.bits(bits) if bits
    names = jungle_slices.reject { |_, (_, _, reverse)| reverse }.transform_values { |start, steps| start..(start + steps - 1) }
    record.slices(at: (0...32).map { |i| i.n16 }).name(**names) # on the record's tempo grid
  end

  # The breaks sampler (a Sampler::Instrument): the slices of
  # .jungle_slices_of on key zones +zone+ semitones wide from note 2 up,
  # each slice's own pitch one semitone above its zone's start and
  # tracking the keys from there (see .jungle_slice_keys).  +record+ is a
  # Sample (.jungle_record by default).  (Chop clips from
  # .jungle_slices_of play on that Slices' own instrument: pass
  # `map: brk.instrument` to .jungle_breaks_voice.)
  def self.jungle_sampler(record = nil, bpm: 165 / 2 ** (3 / 12.0), bits: 12, zone: 11)
    brk = jungle_slices_of(record, bpm: bpm, bits: bits)
    MB::Sound::Sampler::Instrument.new { |inst|
      jungle_slices.each_with_index do |(name, (start, steps, reverse)), i|
        low = 2 + i * zone
        inst.region(reverse ? brk[start...(start + steps)].rev : brk[name], keys: low...(low + zone), root: low + 1)
      end
    }
  end

  # The breaks: one sampler voice playing +map+ (a Sampler::Instrument;
  # .jungle_sampler by default; each slice cuts the last, with a 1.3 ms
  # declick), a 13 kHz lowpass like the sampler's output filter, +grit+ of
  # sample-rate reduction to 30 kHz, a lowpass at +cutoff+ (a number or a
  # node, e.g. a knob), and a little tape saturation.  Velocity 0.75 (MIDI
  # 95) plays a slice as cut.
  def self.jungle_breaks_voice(midi, map: nil, cutoff: 16000, grit: 0.25, level: 1.6)
    map ||= jungle_sampler
    voice = map.sampler(midi) { |v, s| s * v.env(0.0005, 0.01, 1, 0.006, gm: false) * (v.velocity * (1 / 0.75)) }
    out = voice
      .filter(:lowpass, cutoff: 13000, quality: 0.6)
      .decimate(30000, mix: grit)
      .filter(:lowpass, cutoff: cutoff, quality: 0.9)
      .softclip(0.6, 0.98)
    level ? out * level : out
  end

  # Ride, shaker, crash (+source+: a grid Kit with :ride, :maracas, :crash
  # rows, or MIDI with tr808's GM note map), highpassed at 300 Hz.
  def self.jungle_perc(source, ride: { decay: 0.9, tone: 0.7, level: 0.4 }, shaker: { decay: 0.05, level: 0.3 }, accent: 6.db)
    tr808(
      source,
      cymbal: ride,
      maracas: shaker,
      rimshot: { level: 0.2 }, accent: accent
    ).filter(:highpass, cutoff: 300, quality: 0.7)
  end

  # The sub: a sine with a little 2nd harmonic, gliding between legato
  # notes, mono.  The oscillators run free (.free): resetting their phase
  # at a note-on while the last note's release still rang clicked
  # (patches-2, 2026-10-13); the same for the Reese and the flute.
  def self.jungle_sub_voice(midi, level: 0.3, glide: 0.05, release: 0.12)
    sub = synth(midi, voices: 1) { |v|
      p = v.hz.glide(glide, legato: true)
      (p.sine.free + p.transpose(12).sine.free * 0.15) * v.env(0.006, 0.2, 0.85, release, gm: false).legato(:touching)
    }
    level ? sub * level : sub
  end

  # The Reese: two saws +detune+ apart, an octave sine under them, a
  # lowpass breathing between +low+ and +high+ Hz on a 2-bar LFO.
  def self.jungle_reese_voice(midi, level: 0.32, detune: 16.cents, low: 260, high: 700, glide: 0.06, release: 0.15)
    reese = synth(midi, voices: 1) { |v|
      p = v.hz.glide(glide, legato: true)
      saws = p.unison(2, detune: detune, phase: 0.0) { |c, _i| c.saw.free }
      breath = 1.bar.hz.transpose(-12).lfo.at(low..high)
      body = saws.lp4(breath, resonance: 0.2)
      (body * 0.9 + p.sine.free * 0.6) * v.env(0.02, 0.3, 0.9, release, gm: false).legato(:touching)
    }.softclip(0.5, 0.95)
    level ? reese * level : reese
  end

  # The keys (an electric piano), in a hall (+hall+ wet) with a stereo
  # tremolo at +tremolo+ Hz.  +piano+ :tine (the default) plays the tine
  # piano from bin/synths/electric_pianos.rb (.tine_piano_voice; +bark+
  # 0.22 is its bark 1); :fm is the persona's own keys: a phase-modulated
  # sine whose index decays fast (the bark; +bark+ the index) and a faint
  # tine.  patches-4 (2026-10-13; the maintainer preferred the tine piano
  # to these keys on the Listening Bench); before, the keys were :fm.
  # +level+ is the same for both (the tine is trimmed to the FM keys'
  # loudness on the jungle template's stabs plus 5 dB: see
  # JUNGLE_KEYS_TINE_TRIM).
  def self.jungle_keys_voice(midi, level: 0.15, bark: 0.22, tremolo: 4.6, hall: 0.22, piano: :tine, decay: 4.5)
    if piano == :tine
      tine = tine_piano_voice(midi, bark: bark / 0.22, tremolo: 0.22, rate: tremolo, decay: decay)
      return level ? tine.reverb(:hall, mix: hall, **GraphNode::Reverb::OldLevels.tuned(:hall)) * (level * JUNGLE_KEYS_TINE_TRIM) : tine.reverb(:hall, mix: hall, **GraphNode::Reverb::OldLevels.tuned(:hall))
    end
    raise ArgumentError, "Unknown jungle keys piano #{piano.inspect} (:tine or :fm)" unless piano == :fm

    keys = synth(midi, voices: 8) { |v|
      p = v.hz
      index = v.env(0.001, 0.5, 0.15, 0.3, gm: false)
      tine = p.transpose(12 * Math.log2(7)).sine * v.env(0.0005, 0.08, 0, 0.05, gm: false) * 0.06
      (p.sine.pm(p.sine, index * bark) + tine) * v.env(0.002, 1.6, 0.35, 0.35, gm: false)
    }
    trem = tremolo.hz.lfo
    out = stereo(keys * (trem * 0.22 + 0.78), keys * (trem * -0.22 + 0.78)).reverb(:hall, mix: hall, **GraphNode::Reverb::OldLevels.tuned(:hall))
    level ? out * level : out
  end

  # The string pad: five saws per note +detune+ apart, slow attack, a
  # lowpass at +cutoff+, highpassed at 180 Hz, Juno chorus, hall.
  def self.jungle_pad_voice(midi, level: 0.085, cutoff: 2400, detune: 22.cents, hall: 0.35, attack: 1.2, release: 1.8)
    pad = synth(midi, voices: 4) { |v|
      saws = v.hz.unison(5, detune: detune) { |c, _i| c.saw }
      saws.filter(:lowpass, cutoff: cutoff, quality: 0.6) * v.env(attack, 1.0, 0.8, release, gm: false)
    }
    out = pad.filter(:highpass, cutoff: 180, quality: 0.7).chorus(:juno12).reverb(:hall, mix: hall, **GraphNode::Reverb::OldLevels.tuned(:hall))
    level ? out * level : out
  end

  # The flute-ish lead: triangle and sine with a little bandpassed breath,
  # a delayed vibrato, a dotted-eighth echo (+send+ wet, a number or a
  # node; +feedback+) and a hall.
  def self.jungle_flute_voice(midi, send: 0.3, level: 0.17, feedback: 0.35, breath: 0.05, glide: 0.04, attack: 0.04)
    lead = synth(midi, voices: 1) { |v|
      p = v.hz.glide(glide, legato: true).vibrato(5.2, depth: 15.cents, delay: 0.25)
      air = noise.filter(:bandpass, cutoff: 2600, quality: 1.2) * breath
      (p.triangle.free * 0.6 + p.sine.free * 0.5 + air) * v.env(attack, 0.3, 0.8, 0.25, gm: false)
    }
    (level ? lead * level : lead).delay(1.n8.dotted, feedback: feedback, wet: send, dry: 1).reverb(:hall, mix: 0.25, **GraphNode::Reverb::OldLevels.tuned(:hall))
  end

  # The tine piano's trim in .jungle_keys_voice: +15.1 dB since patches-5
  # (2026-10-13; maintainer on genre :jungle with the tine keys: "Both
  # keys mix levels are too low now; need to bump them up"), 5 dB over
  # patches-4's +10.1 (which matched the FM keys' loudness on the stabs,
  # -24.8 vs -24.3 LUFS, but the tine's rounder stabs sat under the pad):
  # in genre :jungle the keys' bars now average -23..-26 dB RMS on the
  # stem (pad -24, flute -23; were -28..-31).  Memory Card's keys and the
  # :jungle_keys preset follow.
  JUNGLE_KEYS_TINE_TRIM = 3.2 * 5.db

  # The knobs each patch's preset has (library-instruments-1; see
  # bin/synths/dnb.rb's DNB_KNOBS): each patch's own values, given as
  # named Constants so --save makes them params.
  JUNGLE_KNOBS = {
    breaks: { cutoff: 16000.0, grit: 0.25 },
    sub: { release: 0.12 }, # (a glide node would make its idle lane sleep, stopping its free sines: not the same sound)
    reese: { glide: 0.06, release: 0.15 },
    keys: { decay: 4.5 },
    pad: { cutoff: 2400.0, attack: 1.2, release: 1.8 },
    flute: { echo: 0.3, glide: 0.04, attack: 0.04 },
  }.freeze

  # The script's patches by name (see the header), with the patch's knobs
  # (JUNGLE_KNOBS, overridden by the script's options) as named Constants
  # (so --save makes them preset params).
  def self.jungle_patch(midi, patch = :keys, **opts)
    k = (JUNGLE_KNOBS[patch] || {}).to_h { |name, v| [name, (opts[name] || v).to_f.constant.named(name.to_s)] }
    case patch
    when :breaks then jungle_breaks_voice(midi, **k)
    when :sub then jungle_sub_voice(midi, **k)
    when :reese then jungle_reese_voice(midi, **k)
    when :keys then jungle_keys_voice(midi, **k)
    when :pad then jungle_pad_voice(midi, **k)
    when :flute then jungle_flute_voice(midi, send: k[:echo], glide: k[:glide], attack: k[:attack])
    when :perc then jungle_perc(midi)
    else raise ArgumentError, "Unknown patch #{patch.inspect}"
    end
  end

  # What each patch sounds like, for preset descriptions.
  JUNGLE_ABOUT = {
    breaks: 'a sliced two-bar funk break on key zones (one slice per key, each cutting the last) at 12 bits, through tape softclip',
    sub: 'a sine with a little second harmonic, gliding between legato notes',
    reese: 'two saws 16 cents apart and an octave sine under a lowpass breathing on a two-bar LFO, warmly softclipped',
    keys: 'the tine piano with a stereo tremolo, in a hall',
    pad: 'five saws per note with a slow attack, a Juno chorus, and a hall',
    flute: 'triangle and sine with bandpassed breath, delayed vibrato, a dotted-eighth echo, and a hall',
    perc: 'a ride, shaker, and crash kit (GM notes)',
  }.freeze

  # What a patch sounds like, for preset descriptions (--save writes it
  # into the document): +what+ is the patch (a Symbol) or a phrase.  Where
  # it came from is .jungle_origin (the document's metadata).
  def self.jungle_description(what)
    return "#{what}." unless what.is_a?(Symbol)
    about = JUNGLE_ABOUT[what]
    "90s jungle #{what}#{about && ": #{about}"}."
  end

  # Where the patches came from, for the documents' metadata (`meta: {
  # origin: }`; library listings and help leave it out).
  def self.jungle_origin(_what = nil)
    'From bin/synths/jungle.rb, first made by Nev Ashdown (Skylark Junction), a fictional 90s atmospheric jungle producer, ' \
      'for the song "Memory Card" (bin/songs/memory_card.rb) ' \
      'in the persona panel experiment of 2026-10-13 (research branch research-persona-jungle).'
  end

  if main_script?(__FILE__)
    synth_script(
      description: ->(p) { jungle_description(p.patch) },
      origin: method(:jungle_origin),
      patch: [:keys, Symbol, '-p', 'Patch to play', [:breaks, :sub, :reese, :keys, :pad, :flute, :perc]],
      cutoff: [nil, Float, '-c', 'Lowpass cutoff in Hz (breaks 16000, pad 2400)', 20.0..16000.0],
      grit: [nil, Float, 'Breaks crusher wet share 0..1 (0.25)', 0.0..1.0],
      glide: [nil, Float, 'Legato glide in seconds (reese 0.06, flute 0.04)', 0.0..0.5],
      attack: [nil, Float, 'Attack in seconds (pad 1.2, flute 0.04)', 0.001..8.0],
      decay: [nil, Float, 'Keys decay in seconds (4.5)', 0.1..20.0],
      release: [nil, Float, 'Release in seconds (sub 0.12, reese 0.15, pad 1.8)', 0.001..10.0],
      echo: [nil, Float, '-e', 'Flute echo send 0..1 (0.3)', 0.0..1.0],
    ) { |midi, p|
      jungle_patch(midi, p.patch, **JUNGLE_KNOBS.values.flat_map(&:keys).uniq.to_h { |n| [n, p[n]] })
    }
  end
end

#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Saves (or checks) the presets that come with mb-sound, in presets/.
#
# Each instrument preset is a bin/synths/ script's patch saved with --save
# (so its numeric options become the document's params), and each effect
# preset an effect method from one of those scripts saved with GraphIO.save.
# The persona panel's patches (2026-10-13; bin/synths/dnb.rb, jungle.rb,
# ambient.rb, funk.rb, named for their genres) were the first, then
# bin/synths/electric_pianos.rb, then the SQ-80 voice's patches
# (bin/synths/sq80_voice.rb, sq80-lib-1), then rack documents (racks R2:
# named racks from bin/songs/rack_demo.rb, saved with their knobs), then
# the wave voices (bin/synths/wave_voices.rb, protos-1: the research-sq80
# prototype patches, grit a param), the library voices, and Kez Volta's
# "N109" sounds (bin/synths/halftime.rb), and instruments from songs
# (bin/synths/song_voices.rb: converted songs and the persona panel's
# later rounds), and the library packs' tables
# (LIBRARY_PATCH_TABLES), the house organ and its amps last; each
# document's description says what it sounds like (the scripts'
# <script>_description) and its metadata where it came from (`meta: {
# origin: }`, the scripts' <script>_origin; fixes-21: library listings
# and help describe the sound only).
# Saves are deterministic (the library's default random seed), so saving
# again after a library change shows what changed in `git diff presets/`.
#
# Usage: $0 [options] [name ...]
#
# Examples:
#     $0                     # saves every preset into presets/
#     $0 dnb_reese jungle_keys
#     $0 --check             # lists presets whose saved text is out of date
#     $0 --list

require 'bundler/setup'
require 'fileutils'
require 'mb-sound'
require_relative 'synths/wave_voices' # (its patches' settings; guarded by main_script?)
require_relative 'synths/dnb' # (its patches' knobs, DNB_KNOBS; the same for the scripts below)
require_relative 'synths/jungle'
require_relative 'synths/funk'
require_relative 'synths/ambient'
require_relative 'synths/electric_pianos'
require_relative 'synths/init_voice'
require_relative 'synths/library_voices'
require_relative 'synths/halftime'
require_relative 'synths/song_voices'
require_relative 'synths/drop_voices'
require_relative 'synths/jungle_voices'
require_relative 'synths/club_voices'
require_relative 'synths/ambient_voices'
require_relative 'synths/studio_voices'
require_relative 'synths/house_organ'

module MB::Sound
  # Command-line options giving a patch's curated knobs (a Hash: name =>
  # value; library-instruments-1), so --save makes each one a param.
  def self.preset_knob_args(knobs)
    knobs.flat_map { |k, v| ["--#{k.to_s.tr('_', '-')}", v.to_s] }
  end

  # The library's preset sources: { name => [script, patch, extra args] }
  # for script patches (saved with --save from spec/test_data/c_major.mid).
  LIBRARY_PRESET_PATCHES = {
    dnb_reese: ['bin/synths/dnb.rb', :reese, *preset_knob_args(DNB_KNOBS[:reese])],
    dnb_sub: ['bin/synths/dnb.rb', :sub, *preset_knob_args(DNB_KNOBS[:sub])],
    dnb_neuro: ['bin/synths/dnb.rb', :neuro, *preset_knob_args(DNB_KNOBS[:neuro])],
    dnb_pad: ['bin/synths/dnb.rb', :pad, *preset_knob_args(DNB_KNOBS[:pad])],
    dnb_pluck: ['bin/synths/dnb.rb', :pluck, *preset_knob_args(DNB_KNOBS[:pluck])],
    dnb_boom: ['bin/synths/dnb.rb', :boom, *preset_knob_args(DNB_KNOBS[:boom])],
    dnb_drums: ['bin/synths/dnb.rb', :drums],
    jungle_breaks: ['bin/synths/jungle.rb', :breaks, *preset_knob_args(JUNGLE_KNOBS[:breaks])],
    jungle_sub: ['bin/synths/jungle.rb', :sub, *preset_knob_args(JUNGLE_KNOBS[:sub])],
    jungle_reese: ['bin/synths/jungle.rb', :reese, *preset_knob_args(JUNGLE_KNOBS[:reese])],
    jungle_keys: ['bin/synths/jungle.rb', :keys, *preset_knob_args(JUNGLE_KNOBS[:keys])],
    jungle_pad: ['bin/synths/jungle.rb', :pad, *preset_knob_args(JUNGLE_KNOBS[:pad])],
    jungle_flute: ['bin/synths/jungle.rb', :flute, *preset_knob_args(JUNGLE_KNOBS[:flute])],
    jungle_perc: ['bin/synths/jungle.rb', :perc],
    ambient_bowl: ['bin/synths/ambient.rb', :bowl, *preset_knob_args(AMBIENT_KNOBS[:bowl])],
    ambient_rin: ['bin/synths/ambient.rb', :rin, *preset_knob_args(AMBIENT_KNOBS[:rin])],
    ambient_gong: ['bin/synths/ambient.rb', :gong],
    ambient_koto: ['bin/synths/ambient.rb', :koto, *preset_knob_args(AMBIENT_KNOBS[:koto])],
    ambient_harp: ['bin/synths/ambient.rb', :harp],
    ambient_drone: ['bin/synths/ambient.rb', :drone, *preset_knob_args(AMBIENT_KNOBS[:drone])],
    ambient_rainstick: ['bin/synths/ambient.rb', :rainstick, *preset_knob_args(AMBIENT_KNOBS[:rainstick])],
    funk_kit: ['bin/synths/funk.rb', :beat],
    funk_perc: ['bin/synths/funk.rb', :perc],
    funk_bass: ['bin/synths/funk.rb', :bass, *preset_knob_args(FUNK_KNOBS[:bass])],
    funk_keys: ['bin/synths/funk.rb', :keys, *preset_knob_args(FUNK_KNOBS[:keys])],
    funk_clav: ['bin/synths/funk.rb', :clav, *preset_knob_args(FUNK_KNOBS[:clav])],
    funk_talkbox: ['bin/synths/funk.rb', :talkbox, *preset_knob_args(FUNK_KNOBS[:talkbox])],
    funk_choir: ['bin/synths/funk.rb', :choir, *preset_knob_args(FUNK_KNOBS[:choir])],
    # (--pickup and --amp given, so they save as params: the script's defaults are each patch's own, nil)
    tine_piano: ['bin/synths/electric_pianos.rb', :tine, '--pickup', '0.5', '--amp', '1', *preset_knob_args(ELECTRIC_PIANO_KNOBS[:tine])],
    tine_crunch: ['bin/synths/electric_pianos.rb', :crunch, '--pickup', '0.5', '--amp', '4', *preset_knob_args(ELECTRIC_PIANO_KNOBS[:tine])],
    reed_piano: ['bin/synths/electric_pianos.rb', :reed, '--pickup', '1.0', *preset_knob_args(ELECTRIC_PIANO_KNOBS[:reed])],
    # The init voice (sound-design-2): the blank patch, every knob a param
    init: ['bin/synths/init_voice.rb', :init, *preset_knob_args(INIT_KNOBS.transform_values(&:first))],
  }.merge(
    # The wave voices (protos-1, 2026-10-23: the research-sq80 prototype
    # patches of 2026-10-06), with each patch's cutoff, resonance, and grit
    # (0: clean) given so they save as params
    WAVE_VOICES.keys.to_h { |n|
      s = WAVE_VOICES.fetch(n)
      [n, ['bin/synths/wave_voices.rb', n, '--cutoff', s[:cutoff].to_s, '--reso', s[:reso].to_s, '--grit', '0.0']]
    },
    # The SQ-80 voice's patches (sq80-lib-1, 2026-10-17), with each patch's
    # cutoff, reso, chop, and flutter given so they save as params (zero
    # chop or flutter is off, baked in)
    SQ80.patch_names.to_h { |n|
      s = SQ80.patch(n).full_settings
      args = %i[cutoff reso chop flutter].reject { |k| s[k] == 0 }.flat_map { |k| ["--#{k}", s[k].to_f.to_s] }
      [:"sq80_#{n}", ['bin/synths/sq80_voice.rb', n, *args]]
    }
  ).freeze

  # Effect presets: { name => [script, params, builder] }; the builder gets
  # the input and a Hash of param Constants (named after the params).
  # The library's instrument level (fixes-21, the maintainer 2026-12-01:
  # one consistent level for library instruments, no Bench): each
  # instrument preset's trim in dB, so the louder of its role's two Bench
  # phrases (Library::Bench.materials_for; the genre template's phrase
  # where a template plays it) measures -12 LUFS integrated at gain 1
  # (before the master), unless that would put its true peak over +6 dBTP
  # (then the peak sets it: drum kits and crackle).  `--levels` measures
  # them (.library_level_of) and prints the trims they need; presets
  # within 0.2 dB have none.  --save-level applies one (`.at(x.db)` on
  # the saved graph); the scripts' patches, live and in songs, keep their
  # own levels.
  LIBRARY_LEVELS = {
    ambient_bowl: -7.9,
    ambient_drone: 7.2,
    ambient_gong: -7.2,
    ambient_harp: 12.2,
    ambient_koto: 3.4,
    ambient_rainstick: 5.7,
    ambient_rin: -2.2,
    anthem_lead: 2.9,
    bleep: -0.6,
    bowed_glass: -2.9,
    braam: -3.2,
    brass_section: -2.0,
    breath_vowel: -0.2,
    cheby_bass: -0.8,
    chip_lead: -3.3,
    coil_tine: -0.7,
    chord_riser: 1.0, # (where its climb lands with a triad: the held-note phrase stops halfway up)
    chord_stab: -1.6,
    clack_kit: 4.8,
    clang: 2.7,
    clean_reese: -3.7,
    color_stab: -1.4,
    digibrass: -3.0,
    dnb_boom: 3.5,
    dnb_drums: -1.4,
    dnb_neuro: -2.2,
    dnb_pad: 7.3,
    dnb_pluck: 5.0,
    dnb_reese: 1.0,
    dnb_sub: -5.3,
    drop_pluck: 0.5,
    dub_chord: 1.4,
    dub_siren: -3.9,
    electric_grand: 0.4,
    fm_bass: -0.4,
    fm_bell_piano: -4.8,
    fm_ep: 1.5,
    foghorn: 1.3,
    funk_bass: 5.4,
    funk_choir: 1.5,
    funk_clav: 3.6,
    funk_keys: 3.2,
    funk_kit: 1.5,
    funk_perc: 5.9,
    funk_talkbox: -1.7,
    garage_bass: -1.7,
    ghost_voice: -7.7,
    grain_pad: -0.4,
    growl_bass: -3.2,
    house_organ: -2.8,
    plate_reed: 3.4,
    hammered_dulcimer: 0.4,
    harpsichord: -3.0,
    hypno_pluck: 1.8,
    init: -5.0,
    jungle_breaks: 0.9,
    jungle_flute: 8.3,
    jungle_keys: 6.2,
    jungle_pad: 9.6,
    jungle_perc: 11.8,
    jungle_reese: 6.2,
    jungle_sub: 4.4,
    ladder_lead: 0.2,
    low_fifth_pad: -4.3,
    membrane_thud: 10.0,
    neon_poly: 4.9,
    noise_bands: 5.5,
    notch_reese: 0.8,
    nylon_pluck: 5.3,
    organ_reso: 0.2,
    partial_keys: -0.7,
    plain_strings: 9.1,
    pulse_bass: 11.5,
    pwm_strings: -0.3,
    reed_piano: -0.9,
    ring_mod_bell: 0.7,
    scan_pad: -1.1,
    short_strings: -1.6,
    sine_sub: -2.1,
    sq80_chop: -0.5,
    sq80_classic: -0.9,
    sq80_flutter_pad: -2.0,
    sq80_glass: -3.4,
    sq80_prime_bass: -2.7,
    sq80_vox_lead: -2.5,
    square_bass: -2.3,
    square_pluck: 8.1,
    string_clav: -0.3,
    supersaw: 3.0,
    sync_lead: -1.1,
    talking_sub: -3.1,
    tape_pad: -10.4,
    tape_pad_high: -8.5,
    tension_pulse: 1.6,
    tine_crunch: 3.5,
    tine_piano: 2.7,
    vinyl_specks: 12.8,
    warm_sub: -2.6,
    window_rain: 17.0,
    wobble_bass: -0.8,
  }.freeze

  LIBRARY_PRESET_EFFECTS = {
    ambient_tape: ['bin/synths/ambient.rb', { wear: { value: 0.6, range: 0.0..1.0, description: 'Tape wear 0..1' } },
                 ->(input, p) { ambient_tape(input, wear: p[:wear]) }],
    ambient_room: ['bin/synths/ambient.rb', { space: { value: 0.5, range: 0.0..1.0, description: 'Room level 0..1' } },
                 ->(input, p) { ambient_room(input, space: p[:space]) }],
    dnb_master: ['bin/synths/dnb.rb', {
                   air: { value: 20.0, range: 20.0..400.0, description: 'Highpass in Hz' },
                   drive: { value: 11.0, range: 0.0..24.0, description: 'Gain in dB into the clipper and limiter' },
                 },
                 ->(input, p) { dnb_master(input, air: p[:air], drive: p[:drive]) }],
    funk_dub_loop: ['bin/synths/funk.rb', {
                      dub: { value: 1.0, range: 0.0..1.0, description: 'Footswitch: 1 records into the 4-bar loop' },
                      keep: { value: 0.82, range: 0.0..0.99, description: 'Loop feedback per pass' },
                    },
                    ->(input, p) { funk_dub_loop(input, dub: p[:dub], keep: p[:keep]) }],
    # The effects the song voices played through (bin/synths/song_voices.rb;
    # a fourth element gives the input's channels).  The bass bus meets the
    # clean Reese at its library level: its input gain takes the Reese's
    # LIBRARY_LEVELS trim back off, so the two in a row play as the song did.
    **SONG_VOICE_EFFECTS.to_h { |name, e|
      params = e[:params].to_h { |k, (value, range, about)| [k, { value: value, range: range, description: about }] }
      trim = -> { e[:trim] ? LIBRARY_LEVELS.fetch(e[:trim], 0.0) : 0.0 }
      [name, ['bin/synths/song_voices.rb', params, ->(input, p) { song_voice_effect(input, name, trim: trim.(), **p) }, { channels: e[:channels] }]]
    },
    # The organ's amps (bin/synths/house_organ.rb)
    **ORGAN_AMPS.to_h { |name, amp|
      value, range, about, options = ORGAN_AMP_DRIVE
      [name, ['bin/synths/house_organ.rb', { drive: { value: value, range: range, description: about, **options } },
              ->(input, p) { organ_amp(input, name, drive: p[:drive]) }, { tags: amp[:tags] }]]
    },
    organ_grit: ['bin/synths/house_organ.rb', { amount: %i[value range description].zip(ORGAN_GRIT[:amount]).to_h },
                 ->(input, p) { organ_grit(input, amount: p[:amount]) }, { tags: ORGAN_GRIT[:tags] }],
  }.freeze

  # Rack presets (rack documents, racks R2): { name => [script, method,
  # description] }; the script's method defines the named rack under the
  # preset's name and returns it.
  LIBRARY_PRESET_RACKS = {
    dub_echo: ['bin/songs/rack_demo.rb', :rack_demo_dub,
               'Rack :dub_echo: dub echoes of the input, ' \
               'knob :space (echo level and feedback) and :tone (the echoes\' lowpass, swinging slowly around the knob)',
               'From bin/songs/rack_demo.rb (racks-r2, 2026-10-17).'],
  }.freeze

  # Set presets (`demo`, ux-r3 item 26): { name => [script, setup method,
  # form method, form options, description] }; the script's setup builds
  # the set (tracks, scenes, knobs, master) in a sandbox Session and its
  # form method the flow, then the Arrangement is saved as a set document.
  # (tunnel_vision since genre-fixes, 2026-10-18, when set documents
  # learned buses, sends, and routes; n109 since n109-1, 2026-11-22, a
  # bundle holding its bounced voices.)
  LIBRARY_PRESET_SETS = {
    night_bus: ['bin/songs/night_bus_flow.rb', :last_stop, :last_stop_form, {},
                'Set :night_bus ("Night Bus: Last Stop", tech house at 126 BPM in A minor): ' \
                'drums, sub, bass, hooks, plucks, pad, riser; scenes intro..outro; knobs :cut, :space, :echo, :air, :morph; ' \
                'its flow (play_form doc.form).  `demo` loads it.',
                'From bin/songs/night_bus_flow.rb (arrangement phase 2).'],
    tunnel_vision: ['bin/songs/tunnel_vision.rb', :tunnel_vision, :tunnel_vision_form, { play: false },
                    'Set :tunnel_vision ("Tunnel Vision", drum & bass at 174 BPM in F minor, ' \
                    'the buses demo): drums, Reese, sub, neuro, boom, riser, pad, pluck; a :hall bus (ducked by the kick) and an :echo bus with sends, ' \
                    'the basses ducked by the drums\' kick voice; scenes intro..tail; knobs :cut, :grit, :space, :air, :lift; ' \
                    'its flow (play_form doc.form).  `demo :tunnel_vision` loads it.',
                    'From bin/songs/tunnel_vision.rb, Kez Volta\'s song in the persona panel experiment of 2026-10-13 (research branch research-persona-edm).'],
    memory_card: ['bin/songs/memory_card.rb', :memory_card, :memory_card_form, { play: false },
                  'Set :memory_card ("Memory Card (Sunrise Mix)", optimistic atmospheric jungle at 165 BPM in D minor / F major): ' \
                  'a sliced break played from chop patterns, sub, Reese, Rhodes, string pad, flute lead, ride; ' \
                  'scenes intro..outro; its flow (play_form doc.form).  `demo :memory_card` loads it.',
                  'From bin/songs/memory_card.rb, the song Nev Ashdown (Skylark Junction) wrote in the persona panel experiment ' \
                  'of 2026-10-13 (research branch research-persona-jungle).'],
    n109: ['bin/songs/n109.rb', :n109, :n109_form, { play: false },
           'Set :n109 ("N109", half-time drum & bass at 174 BPM in F Phrygian, its second version): ' \
           'rain, vinyl, the bounced ghost voice and its answer, five clack kit tracks, the talking sub, tape pads, the smear, the grain cloud, ' \
           'the downpour, the stop bell, the notch Reese; hall, plate, and dub buses; scenes weather..last_word; the knob :variant ' \
           '(0 the first version, 1 the second) and the tracks\' preset knobs; its flow (play_form doc.form).  `demo :n109` loads it.',
           'From bin/songs/n109.rb (n109-1, 2026-11-22), Kez Volta\'s half-time B-side in the persona panel\'s third round.'],
  }.freeze

  # The MIDI file script patches are saved from.
  LIBRARY_PRESET_MIDI = 'spec/test_data/c_major.mid'

  # Every library preset name.
  # The FDN reverb fitted by reverb_match (MB::Sound::ReverbMatch,
  # conv-reverb-1, 2026-11-06) to synthesized impulses: exponential noise
  # tails with these octave T60s (spec/support/synthetic_sounds.rb's
  # impulse_response, plus a few early reflections for the room and hall;
  # the generator is `make_impulses.rb` in the private Bench set conv-reverb-1).
  # The values are the fit's, stored (a fit renders the reverb about 70
  # times); saved as effect documents with a mix param through
  # ReverbMatch.graph, as ReverbMatch#save writes them.
  LIBRARY_PRESET_FITS = {
    fit_room: {
      settings: { room_size: 0.9, decay: 0.8317, damping: 0.7656, predelay: 0.0, wet: 1, dry: 0, seed: 1, level: 1.8945, extra_time: 1.4 },
      eq: { 125 => 7.52, 250 => 4.1, 500 => 1.63, 1000 => 1.13, 4000 => -2.69, 8000 => -11.87 }, width: 0.773,
      tags: %i[fitted small dark], about: 'A small dark room (T60 0.92 s at 125 Hz to 0.30 s at 8 kHz), the FDN fitted by reverb_match to a synthesized impulse',
    },
    fit_hall: {
      settings: { room_size: 0.9, decay: 2.583, lowpass: 8786.6, predelay: 0.00225, wet: 1, dry: 0, seed: 1, level: 1.8429, extra_time: 4.5 },
      eq: { 125 => 3.58, 250 => 1.9, 500 => 0.9, 1000 => -1.25, 2000 => -1.34, 4000 => -1.71, 8000 => -2.07 }, width: 0.882,
      tags: %i[fitted big warm], about: 'A warm hall (T60 3.0 s at 125 Hz to 1.0 s at 8 kHz), the FDN fitted by reverb_match to a synthesized impulse',
    },
    fit_space: {
      settings: { room_size: 0.9, decay: 5.3665, damping: 0.8032, channels: 16, predelay: 0.02104, wet: 1, dry: 0, seed: 1, level: 1.4454, extra_time: 8.4 },
      eq: { 125 => -0.78, 1000 => -0.8, 2000 => -0.26, 4000 => -0.83, 8000 => 2.56 }, width: 0.959,
      tags: %i[fitted huge long], about: 'A big space (T60 5.6 s at 125 Hz to 2.6 s at 8 kHz), the FDN fitted by reverb_match to a synthesized impulse',
    },
  }.freeze

  # The library voices (bin/synths/library_voices.rb, library-voices-1,
  # 2026-11-13): one instrument per synthesis approach, saved in this
  # process (not through the script's --save) so their tags go into the
  # header with the description; every knob is a param.
  LIBRARY_PRESET_VOICES = LIBRARY_VOICES.keys.freeze

  # Kez Volta's "N109" sounds (bin/synths/halftime.rb, n109-1, 2026-11-22),
  # saved in this process like the library voices (tags in the header);
  # every knob is a param (`variant` on the ones with two versions).
  LIBRARY_PRESET_HALFTIME = HALFTIME_PATCHES.keys.freeze

  # Instruments that first played in songs (bin/synths/song_voices.rb,
  # library-additions-1, 2026-12-12), saved in this process like the
  # halftime sounds.
  LIBRARY_PRESET_SONG_VOICES = SONG_VOICES.keys.freeze

  # The patch tables saved in this process with their tags in the header
  # and every knob a param: [table, builder, script, description, origin]
  # (the builder takes the MIDI and the patch name, the description and
  # origin the patch name).
  LIBRARY_PATCH_TABLES = [
    [HALFTIME_PATCHES, :halftime_patch, 'bin/synths/halftime.rb', :halftime_description, :halftime_origin],
    [SONG_VOICES, :song_voice, 'bin/synths/song_voices.rb', :song_voices_description, :song_voices_origin],
    [DROP_VOICES, :drop_voice, 'bin/synths/drop_voices.rb', :drop_voices_description, :drop_voices_origin],
    [JUNGLE_VOICES, :jungle_voice, 'bin/synths/jungle_voices.rb', :jungle_voices_description, :jungle_voices_origin],
    [CLUB_VOICES, :club_voice, 'bin/synths/club_voices.rb', :club_voices_description, :club_voices_origin],
    [AMBIENT_VOICES, :ambient_voice, 'bin/synths/ambient_voices.rb', :ambient_voices_description, :ambient_voices_origin],
    [STUDIO_VOICES, :studio_voice, 'bin/synths/studio_voices.rb', :studio_voices_description, :studio_voices_origin],
    [HOUSE_ORGANS, :house_organ, 'bin/synths/house_organ.rb', :house_organ_description, :house_organ_origin],
  ].freeze

  def self.library_preset_names
    LIBRARY_PRESET_PATCHES.keys + LIBRARY_PRESET_VOICES + LIBRARY_PATCH_TABLES.flat_map { |table, *| table.keys } +
      LIBRARY_PRESET_EFFECTS.keys + LIBRARY_PRESET_RACKS.keys + LIBRARY_PRESET_SETS.keys + LIBRARY_PRESET_FITS.keys
  end

  # Saves library preset +name+ into +dir+ (presets/ by default), returning
  # its path.
  # The library's instrument level: LUFS on an instrument's louder role
  # phrase at gain 1, and the true peak's limit (see LIBRARY_LEVELS).
  LIBRARY_LUFS = -12.0
  LIBRARY_PEAK = 6.0

  # The library entry of instrument preset +name+, or nil.
  def self.library_instrument(name, family: :preset)
    Library.index.entries(kind: :instrument).find { |e| e.family == family.to_sym && e.name == name.to_sym }
  end

  # Families of library instruments the level covers (presets here; struck
  # instruments, booms, genre patches, and 808s in their own classes:
  # Struck::LEVELS, Boom's preset levels, Genre::Patches::LEVELS, Bass808's
  # level param).
  LEVEL_FAMILIES = %i[preset struck boom genre_patch bass808].freeze

  # The LUFS family +family+ sits at: booms 6 dB under (the maintainer's
  # boom-3 pick, kept when he asked to level them all, 2026-12-02).
  def self.library_lufs(family)
    family.to_sym == :boom ? LIBRARY_LUFS - 6 : LIBRARY_LUFS
  end

  # [louder phrase, LUFS, dBTP, trim dB] for library instrument +name+ as
  # shipped (each phrase of its Bench role rendered at gain 1, BS.1770),
  # the trim being what it needs on top of its LIBRARY_LEVELS entry to
  # sit at the library level.
  def self.library_level_of(name, family: :preset)
    entry = library_instrument(name, family: family) or raise ArgumentError, "No library instrument #{family}:#{name}"
    key, lufs, peak = Library::Bench.level_of(entry)
    return [nil, nil, nil, 0.0] unless key
    [key, lufs, peak, [library_lufs(family) - lufs, LIBRARY_PEAK - peak].min]
  end

  # +graph+ at preset +name+'s library level (LIBRARY_LEVELS), as
  # --save-level saves it.
  def self.library_level(graph, name)
    db = LIBRARY_LEVELS[name]
    db ? graph.at(db.db) : graph
  end

  def self.save_library_preset(name, dir: GraphIO.library_presets_dir)
    root = File.expand_path('..', __dir__)
    if (patch = LIBRARY_PRESET_PATCHES[name])
      script, which, *extra = patch
      env = { 'MB_SOUND_PRESETS' => dir }
      level = LIBRARY_LEVELS[name] ? ['--save-level', LIBRARY_LEVELS[name].to_s] : []
      out = IO.popen(env, [File.join(root, script), '-q', '-p', which.to_s, *extra, *level, '--save', name.to_s, File.join(root, LIBRARY_PRESET_MIDI), err: [:child, :out]], chdir: root, &:read)
      raise "#{script} -p #{which} --save #{name} failed: #{out}" unless $?.success?
      library_preset_file(dir, name)
    elsif LIBRARY_PRESET_VOICES.include?(name)
      s = LIBRARY_VOICES.fetch(name)
      MB::Sound.with_seed(0) do
        Dir.chdir(root) do
          midi = Notes.new(LIBRARY_PRESET_MIDI)
          params = s[:knobs].to_h { |k, (value, range, description)| [k, { value: value, range: range, description: description }] }
          GraphIO.save(
            File.join(dir, "#{name}#{GraphIO::EXTENSION}"), library_level(library_voice(midi, name), name),
            inputs: { midi: midi }, params: params, options: { patch: name }, from: 'bin/synths/library_voices.rb', kind: :synth,
            meta: { description: library_voices_description(name), origin: library_voices_origin(name), tags: s[:tags] }
          )
        end
      end
    elsif (table = LIBRARY_PATCH_TABLES.find { |t, *| t.key?(name) })
      patches, builder, script, description, origin = table
      s = patches.fetch(name)
      MB::Sound.with_seed(0) do
        Dir.chdir(root) do
          midi = Notes.new(LIBRARY_PRESET_MIDI)
          params = s[:knobs].to_h { |k, (value, range, about, options)| [k, { value: value, range: range, description: about, **options.to_h }] }
          GraphIO.save(
            File.join(dir, "#{name}#{GraphIO::EXTENSION}"), library_level(public_send(builder, midi, name), name),
            inputs: { midi: midi }, params: params, options: { patch: name }, from: script, kind: :synth,
            meta: { description: public_send(description, name), origin: public_send(origin, name), tags: s[:tags] }
          )
        end
      end
    elsif (effect = LIBRARY_PRESET_EFFECTS[name])
      script, params, builder, options = effect
      require File.join(root, script)
      MB::Sound.with_seed(0) do
        input = ArrayInput.new(data: Array.new(options&.fetch(:channels, 1) || 1) { Numo::SFloat.zeros(1) })
        constants = params.to_h { |k, spec| [k, spec[:value].constant.named(k.to_s)] }
        graph = builder.call(input, constants)
        Dir.chdir(root) do
          family = File.basename(script, '.rb')
          description = MB::Sound.public_send(:"#{family}_description", name.to_s.delete_prefix("#{family}_").to_sym)
          origin = MB::Sound.public_send(:"#{family}_origin", name)
          GraphIO.save(
            File.join(dir, "#{name}#{GraphIO::EXTENSION}"), graph,
            inputs: { input: input }, params: params, from: script, kind: :effect,
            meta: { description: description, origin: origin, tags: options&.fetch(:tags, nil) }.compact
          )
        end
      end
    elsif (rk = LIBRARY_PRESET_RACKS[name])
      script, method, description, origin = rk
      require File.join(root, script)
      MB::Sound.with_seed(0) do
        rack = Session.with_context(session: Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false))) {
          MB::Sound.public_send(method, name)
        }
        Dir.chdir(root) do
          GraphIO.save(File.join(dir, "#{name}#{GraphIO::EXTENSION}"), rack, from: script, meta: { description: description, origin: origin })
        end
      end
    elsif (st = LIBRARY_PRESET_SETS[name])
      script, setup, form, form_options, description, origin = st
      require File.join(root, script)
      MB::Sound.with_seed(0) do
        # (its own transport: the set sets the tempo and meter)
        box = Session.new(realtime: false, output: NullOutput.new(channels: 2, sleep: false), transport: Sequence::Transport.new(bpm: 120))
        begin
          Dir.chdir(root) do
            Session.with_context(session: box) do
              MB::Sound.public_send(setup)
              MB::Sound.public_send(form, **form_options)
            end
            GraphIO.save(File.join(dir, "#{name}#{GraphIO::EXTENSION}"), box.arrangement, from: script, meta: { description: description, origin: origin })
          end
        ensure
          box.close
        end
      end
    elsif (fit = LIBRARY_PRESET_FITS[name])
      MB::Sound.with_seed(0) do
        input = ArrayInput.new(data: [Numo::SFloat.zeros(1)])
        mix = ReverbMatch::PRESET_MIX
        graph = ReverbMatch.graph(input, settings: fit[:settings], eq: fit[:eq], width: fit[:width], mix: mix.constant.named('mix'))
        GraphIO.save(
          File.join(dir, "#{name}#{GraphIO::EXTENSION}"), graph,
          inputs: { input: input }, params: { mix: ReverbMatch::PRESET_PARAM.merge(value: mix) }, from: 'bin/save_presets.rb',
          kind: :effect, meta: { description: fit[:about], tags: fit[:tags] }
        )
      end
    else
      raise ArgumentError, "No library preset #{name}#{GraphIO.suggest(name, library_preset_names)}"
    end
  end

  # The document file of preset +name+ in +dir+ (a plain document or a
  # bundle's), or nil.
  def self.library_preset_file(dir, name)
    plain = File.join(dir, "#{name}#{GraphIO::EXTENSION}")
    return plain if File.file?(plain)

    bundled = File.join(dir, "#{name}.mbg", "#{name}#{GraphIO::EXTENSION}")
    File.file?(bundled) ? bundled : nil
  end

  # The text of a preset document without the lines that change on every
  # save (the time and the library version) and with its format version
  # left out (a format bump alone doesn't make every preset out of date),
  # for comparisons.  An envelope's `.legato(:touching)` counts as the
  # scripts' `.legato`: the presets keep how notes that touch sounded before
  # 2026-12-25, when the scripts' word changed its meaning.
  def self.preset_body(path)
    File.read(path).lines.reject { |l| l.match?(/^\s*(saved|mb_sound):/) }.join.sub(/^graph \d+,/, 'graph N,').gsub('.legato(:touching)', '.legato')
  end

  if main_script?(__FILE__)
    script(
      check: [false, '-c', 'Save into a temporary directory and list presets whose text differs from presets/ (exit 1 if any)'],
      list: [false, '-l', 'List the library presets and where they come from'],
      levels: [false, 'Measure library instruments against the library level and print what each needs (names: presets, family:name, or struck, boom, genre_patch, bass808)'],
    ) { |names, p|
      given = names.map(&:to_s)
      names = names.empty? ? library_preset_names : names.map(&:to_sym)
      if p.levels
        # (names: presets, family:name, or a family; none: every family)
        pairs = if given.empty?
                  LEVEL_FAMILIES.flat_map { |f| Library.index.entries(kind: :instrument).select { |e| e.family == f }.map { |e| [f, e.name] } }
                else
                  given.flat_map { |g|
                    f, n = g.include?(':') ? g.split(':', 2).map(&:to_sym) : [nil, g.to_sym]
                    next Library.index.entries(kind: :instrument).select { |e| e.family == n }.map { |e| [n, e.name] } if f.nil? && LEVEL_FAMILIES.include?(n)
                    [[f || :preset, n]]
                  }
                end
        pairs.select { |f, n| library_instrument(n, family: f) }.each do |f, n|
          key, lufs, peak, trim = library_level_of(n, family: f)
          now = f == :preset ? format('level %+5.1f, ', LIBRARY_LEVELS.fetch(n, 0.0)) : ''
          puts format('%-26s %-14s %7.2f LUFS %6.2f dBTP  %sneeds %+5.1f more', "#{f}:#{n}", key, lufs || -Float::INFINITY, peak || -Float::INFINITY, now, trim)
          $stdout.flush
        end
      elsif p.list
        names.each do |n|
          src = LIBRARY_PRESET_PATCHES[n]&.then { |s, w, *| "#{s} -p #{w}" } ||
                (LIBRARY_PRESET_VOICES.include?(n) ? "bin/synths/library_voices.rb -p #{n}" : nil) ||
                LIBRARY_PATCH_TABLES.find { |t, *| t.key?(n) }&.then { |_, _, script, *| "#{script} #{n}" } ||
                LIBRARY_PRESET_RACKS[n]&.then { |s, m, *| "#{s} #{m} (rack)" } ||
                LIBRARY_PRESET_SETS[n]&.then { |s, m, *| "#{s} #{m} (set)" } ||
                LIBRARY_PRESET_FITS[n]&.then { 'reverb_match fit (effect)' } ||
                "#{LIBRARY_PRESET_EFFECTS.fetch(n)[0]} (effect)"
          puts "#{n.to_s.ljust(16)} #{src}"
        end
      elsif p.check
        require 'tmpdir'
        stale = Dir.mktmpdir do |dir|
          names.reject { |n|
            save_library_preset(n, dir: dir)
            old = library_preset_file(GraphIO.library_presets_dir, n)
            old && preset_body(old) == preset_body(library_preset_file(dir, n))
          }
        end
        stale.each { |n| puts "#{n}: out of date (bin/save_presets.rb #{n})" }
        exit 1 unless stale.empty?
        puts "#{names.length} preset#{names.length == 1 ? '' : 's'} up to date"
      else
        names.each { |n| puts "Saved #{n} to #{save_library_preset(n)}" }
      end
    }
  end
end

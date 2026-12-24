# Where each control of ten instruments belongs, written by hand from their
# patches before the slot table's code (live knobs M5, the thin layout), so
# views that all read one wrong table still fail (surface_slots_spec.rb).
#
# { instrument => { section => [page, ...] } }, a page its eight columns: the
# knob's name without its track (a knob the first touch makes by the name it
# would have), nil an empty column.  A page ending in :rest lists only its
# first columns.  Sections left out have no columns.
#
# The rules: the amp envelope on ENV (AMP's first page) 5-8, a pitch or mod
# envelope on 1-4; the main filter's cutoff and resonance on FILTER 1-2, its
# envelope on 5-8 (moved there from ENV 1-4 on 2026-12-23, the maintainer:
# "filter env is on amp page; this is wrong"); everything else in the inspector's order,
# oscillator phases last; a kit voice's tune, decay, and level first.
#
# Inner knobs were named again when paths began to route from names (K40,
# 2026-12-21): only their names changed here, each column's value compared
# with the one before.  The init voice's SOURCE is the one row whose settings
# changed: its `mix` became level1 (OSC1's row, `mix`'s column) and level2
# (OSC2's row; tune2, am, and glide each one column later; K18).  fm_ep's own
# tine, index, and ratio come before its operators' depths (2026-12-22).
#
# A reverb's decay turns as it plays since bus-containers-1, so it has a column
# before the reverb's amount, in the order Inspect::Settings::MAIN has them: on
# jungle_keys's and dnb_pad's FX, with `mix` one column later.
module ExpectedSlots
  SYNTHS = {
    init: {
      source: [
        %w[wave1 level1 fm wave2 sync level2 tune2 am],
        ['glide', 'phase', 'wavetable_phase', nil, nil, nil, nil, nil],
      ],
      filter: [%w[cutoff resonance fenv filter/drive filter/cutoff/env/attack fdecay filter/cutoff/env/sustain release]],
      amp: [[nil, nil, nil, nil, 'attack', 'decay', 'sustain', 'release']],
    },
    jungle_keys: {
      source: [
        ['mix/sine[2].level', 'mix/sine[1].level', 'mix/sine.level', 'env/attack', 'env/decay', 'env/sustain', 'env/release', 'env[2]/attack'],
        ['env[2]/decay', 'env[2]/sustain', 'env[2]/release', 'phase', 'sine_phase', 'sine2_phase', nil, nil],
      ],
      amp: [['env[1]/attack', 'env[1]/decay', 'env[1]/sustain', 'env[1]/release', 'amp_env/attack', 'decay', 'amp_env/sustain', 'amp_env/release']],
      mod: [['frequency', 'amplitude_at', 'lfo_phase', nil, nil, nil, nil, nil]],
      fx: [['cutoff', 'quality', 'threshold', 'reverb/decay', 'mix', 'limit', nil, nil]],
    },
    acid: {
      source: [['glide', 'phase', nil, nil, nil, nil, nil, nil]],
      filter: [
        %w[cutoff diode/resonance drive env_mod diode/cutoff/acid_env/attack diode/cutoff/acid_env/decay diode/cutoff/acid_env/sustain diode/cutoff/acid_env/release],
        ['diode/cutoff/mix/accent_sweep.level', 'diode/cutoff/mix/acid_env.level', 'mix/accent.level', nil, nil, nil, nil, nil],
      ],
      amp: [[nil, nil, nil, nil, 'env/attack', 'env/decay', 'env/sustain', 'env/release']],
      fx: [['filter_cutoff', 'quality', 'threshold', 'limit', nil, nil, nil, nil]],
    },
    house_bass: {
      source: [['phase', 'sine_phase', nil, nil, nil, nil, nil, nil]],
      filter: [['cutoff', 'lp4/resonance', 'env', 'lp4/drive', 'lp4/cutoff/env/attack', 'filter_decay', 'lp4/cutoff/env/sustain', 'lp4/cutoff/env/release']],
      amp: [[nil, nil, nil, nil, 'env/attack', 'env/decay', 'sustain', 'env/release']],
      fx: [['threshold', 'body', 'mix/sine.level', 'mix/lp4.level', 'limit', nil, nil, nil]],
    },
    # (two amp envelopes, the body's tail with the declared decay first; two
    # index envelopes, the body's with the declared release first)
    fm_ep: {
      source: [
        ['tine', 'index', 'sine[1]/phase_mod/tone.level', 'sine/phase_mod/tone.level', 'mix[1]/env[1].level', 'mix[1]/env.level', 'env[3]/attack', 'env[3]/decay'],
        ['env[3]/sustain', 'env[3]/release', 'env[4]/attack', 'env[4]/decay', 'env[4]/sustain', 'env[4]/release', 'phase', nil],
      ],
      amp: [
        ['env/attack', 'env/decay', 'env/sustain', 'release', 'env[2]/attack', 'decay', 'env[2]/sustain', 'release'],
        ['env[1]/attack', 'env[1]/decay', 'env[1]/sustain', nil, nil, nil, nil, nil],
      ],
      mod: [['ratio', 'tone[1]/frequency/freq.level', 'tone_phase', nil, nil, nil, nil, nil]],
      fx: [['cutoff', 'quality', nil, nil, nil, nil, nil, nil]],
    },
    # (struck: no envelope; `space`, on no row, after SOURCE's own)
    ambient_bowl: {
      source: [['decay', 'beat', 'space', nil, nil, nil, nil, nil]],
      fx: [['reverb_decay', 'dry', 'wet', 'position', 'room_size', 'damping', 'predelay', nil]],
    },
    dnb_pad: {
      source: [['mix', 'detune', 'spread', 'phase', nil, nil, nil, nil]],
      filter: [['cutoff', 'lp4/resonance', 'lp4/drive', nil, nil, nil, nil, nil]],
      amp: [[nil, nil, nil, nil, 'attack', 'env/decay', 'env/sustain', 'release']],
      fx: [['filter_cutoff', 'quality', 'reverb/decay', 'reverb_mix', nil, nil, nil, nil]],
    },
    dnb_reese: {
      source: [['mix', 'detune', 'glide', 'spread', 'phase', nil, nil, nil]],
      filter: [['cutoff', 'resonance', 'lp4/drive', nil, nil, nil, nil, nil]],
      amp: [
        [nil, nil, nil, nil, 'env/attack', 'env/decay', 'env/sustain', 'env/release'],
        ['threshold', 'drive', 'limit', nil, nil, nil, nil, nil],
      ],
      mod: [['lfo_bars', 'lfo_depth', 'delay', 'from', nil, nil, nil, nil]],
      fx: [['low_cut', 'quality', nil, nil, nil, nil, nil, nil]],
    },
  }.freeze

  # Kits: { voice => [its key (1-8 the upper row, 9-16 the lower), its first
  # page's columns] }, the same whichever pattern plays.
  KITS = {
    tr808: {
      kick: [1, ['kick/tune', 'kick/decay', 'kick/level', 'kick/tone', 'kick/sigh', :rest]],
      snare: [2, ['snare/tune', 'snare/decay', 'snare/level', 'snare/tone', 'snare/snappy', :rest]],
      clap: [3, [nil, 'clap/decay', 'clap/level', 'clap/tone', :rest]],
      rimshot: [4, ['rimshot/tune', 'rimshot/decay', 'rimshot/level', 'rimshot/tone', :rest]],
      closed_hat: [5, [nil, 'closed_hat/decay', 'closed_hat/level', 'closed_hat/tone', :rest]],
      open_hat: [6, [nil, 'open_hat/decay', 'open_hat/level', 'open_hat/tone', :rest]],
      cymbal: [7, [nil, 'cymbal/decay', 'cymbal/level', 'cymbal/tone', :rest]],
      cowbell: [8, ['cowbell/tune', 'cowbell/decay', 'cowbell/level', 'cowbell/tone', :rest]],
      low_tom: [9, ['low_tom/tune', 'low_tom/decay', 'low_tom/level', 'low_tom/tone', 'low_tom/snappy', :rest]],
      mid_tom: [10, ['mid_tom/tune', 'mid_tom/decay', 'mid_tom/level', :rest]],
      high_tom: [11, ['high_tom/tune', 'high_tom/decay', 'high_tom/level', :rest]],
      low_conga: [12, ['low_conga/tune', 'low_conga/decay', 'low_conga/level', 'low_conga/tone', :rest]],
      mid_conga: [13, ['mid_conga/tune', 'mid_conga/decay', 'mid_conga/level', :rest]],
      high_conga: [14, ['high_conga/tune', 'high_conga/decay', 'high_conga/level', :rest]],
      claves: [15, ['claves/tune', 'claves/decay', 'claves/level', 'claves/tone', :rest]],
      maracas: [16, [nil, 'maracas/decay', 'maracas/level', 'maracas/tone', :rest]],
    },
    tr909: {
      kick: [1, ['kick/tune', 'kick/decay', 'kick/level', 'kick/attack', 'kick/punch', 'kick/drive', :rest]],
      snare: [2, ['snare/tune', 'snare/decay', 'snare/level', 'snare/tone', 'snare/snappy', :rest]],
      clap: [3, [nil, 'clap/decay', 'clap/level', 'clap/tone', :rest]],
      rimshot: [4, ['rimshot/tune', 'rimshot/decay', 'rimshot/level', :rest]],
      closed_hat: [5, ['closed_hat/tune', 'closed_hat/decay', 'closed_hat/level', :rest]],
      open_hat: [6, ['open_hat/tune', 'open_hat/decay', 'open_hat/level', :rest]],
      crash: [7, ['crash/tune', nil, 'crash/level', :rest]],
      ride: [8, ['ride/tune', nil, 'ride/level', :rest]],
      low_tom: [9, ['low_tom/tune', 'low_tom/decay', 'low_tom/level', :rest]],
      mid_tom: [10, ['mid_tom/tune', 'mid_tom/decay', 'mid_tom/level', :rest]],
      high_tom: [11, ['high_tom/tune', 'high_tom/decay', 'high_tom/level', :rest]],
    },
  }.freeze
end

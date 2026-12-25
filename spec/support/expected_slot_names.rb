# What expected_slots.rb's settings are called since every number a node
# declares is a knob (live knobs M5, 2026-12-22): { instrument => { the name
# there => the name now } }.  The table is what he feels under his hands and
# doesn't change; a number that got a knob of its own has its path instead of
# the name its first touch would have made (`phase` => `saw/phase`), and an
# operator's envelope is named under the setting it moves.  Each pair was at
# the same column with the same value on 2472b9ba9 (the table's code) and here.
module ExpectedSlots
  NAMES = {
    init: {
      'phase' => 'osc1/phase', 'wavetable_phase' => 'osc2/phase',
    },
    jungle_keys: {
      'env/attack' => 'sine/phase_mod/env/attack', 'env/decay' => 'sine/phase_mod/env/decay', 'env/sustain' => 'sine/phase_mod/env/sustain',
      'env/release' => 'sine/phase_mod/env/release', 'env[2]/attack' => 'env/attack', 'env[2]/decay' => 'env/decay', 'env[2]/sustain' => 'env/sustain',
      'env[2]/release' => 'env/release', 'env[1]/attack' => 'sine[1]/phase_mod/env/attack', 'env[1]/decay' => 'sine[1]/phase_mod/env/decay',
      'env[1]/sustain' => 'sine[1]/phase_mod/env/sustain', 'env[1]/release' => 'sine[1]/phase_mod/env/release',
      'frequency' => 'pan/position/lfo/frequency', 'amplitude_at' => 'pan/position/lfo/amplitude',
      'cutoff' => 'filter/cutoff', 'quality' => 'filter/quality', 'threshold' => 'softclip/threshold',
      'mix' => 'reverb/mix', 'limit' => 'softclip/limit',
    },
    acid: {
      'phase' => 'saw/phase', 'filter_cutoff' => 'filter/cutoff', 'quality' => 'filter/quality', 'threshold' => 'softclip/threshold',
      'limit' => 'softclip/limit',
    },
    house_bass: {
      'phase' => 'saw/phase', 'sine_phase' => 'sine/phase', 'threshold' => 'softclip/threshold', 'limit' => 'softclip/limit',
    },
    fm_ep: {
      'sine[1]/phase_mod/tone.level' => 'sine[1]/phase_mod/tone.amount', 'sine/phase_mod/tone.level' => 'sine/phase_mod/tone.amount',
      'env[3]/attack' => 'sine[1]/phase_mod/env/attack', 'env[3]/decay' => 'sine[1]/phase_mod/env/decay',
      'env[3]/sustain' => 'sine[1]/phase_mod/env/sustain', 'env[3]/release' => 'sine[1]/phase_mod/env/release', 'env[4]/attack' => 'env[2]/attack',
      'env[4]/decay' => 'env[2]/decay', 'env[4]/sustain' => 'env[2]/sustain', 'env[4]/release' => 'env[2]/release', 'phase' => 'sine[1]/phase',
      'env/attack' => 'sine/phase_mod/env/attack', 'env/decay' => 'sine/phase_mod/env/decay', 'env/sustain' => 'sine/phase_mod/env/sustain',
      'env[2]/attack' => 'env[1]/attack', 'env[2]/sustain' => 'env[1]/sustain', 'env[1]/attack' => 'env/attack', 'env[1]/decay' => 'env/decay',
      'env[1]/sustain' => 'env/sustain', 'tone[1]/frequency/freq.level' => 'sine[1]/phase_mod/tone/frequency/freq.amount', 'tone_phase' => 'phase',
      'cutoff' => 'filter/cutoff', 'quality' => 'filter/quality',
    },
    ambient_bowl: {
      'reverb_decay' => 'reverb/decay', 'beat' => 'resonate/beat', 'dry' => 'reverb/dry', 'wet' => 'reverb/wet', 'position' => 'pan/position', 'predelay' => 'reverb/predelay',
    },
    dnb_pad: {
      'filter_cutoff' => 'filter/cutoff', 'quality' => 'filter/quality', 'reverb_mix' => 'reverb/mix',
    },
    dnb_reese: {
      'threshold' => 'softclip/threshold', 'limit' => 'softclip/limit', 'quality' => 'filter[1]/quality',
    },
  }.freeze
end

# YJIT for bin/ scripts (MB_SOUND_YJIT=1 in their shebang), before the
# library loads.
require_relative 'sound/jit'

require 'cmath'
require 'numo/narray'

require 'mb-math'
require 'mb-util'

# The terminal UI's generic layers (gems/mb-term)
require 'mb/term'

# RANDOM_SEED makes random sounds repeatable (e.g. for bin/null_test.rb):
# Kernel#rand here, and the root seed (RandomMethods), which Tone#rnd,
# Tone#noise, and spectral Noise draw from.
srand(Integer(ENV['RANDOM_SEED'])) if ENV['RANDOM_SEED']

# Load C extensions
require_relative 'fast_sound'
require_relative 'sound/fast_resample'
require_relative 'sound/fast_wavetable'
require_relative 'sound/fast_delay'
require_relative 'sound/fast_synth'
require_relative 'sound/fast_clip'
require_relative 'sound/fast_arithmetic'
require_relative 'sound/fast_envelope'
require_relative 'sound/fast_filter'
require_relative 'sound/fast_resonator'
require_relative 'sound/fast_reverb'
require_relative 'sound/fast_convolve'
require_relative 'sound/fast_unison'
require_relative 'sound/fast_control'
require_relative 'sound/fast_loudness'
require_relative 'sound/fast_dynamics'
require_relative 'sound/fast_lofi'
require_relative 'sound/fast_generative'
require_relative 'sound/fast_texture'
require_relative 'sound/fast_ui'
require_relative 'sound/fast_audio'
require_relative 'sound/fast_midi'
require_relative 'sound/no_devices'
require_relative 'sound/fast_recipe'
MB::Sound::JIT.mark_iterators # (before YJIT has compiled much: see JIT.read_frames)
require_relative 'sound/fast_latency'
require_relative 'sound/process_stats'
# (a C extension older than its sources: a clear load error, not a
# NameError deep in a kernel registration)
require_relative 'sound/stale_extension'
MB::Sound::StaleExtension.guard(*MB::Sound::StaleExtension.modules)
# The kernel registry and its one switch (MB::Sound.kernels)
require_relative 'sound/kernels'
require_relative 'sound/finite'

require_relative 'sound/one_line_print'
require_relative 'sound/ruby_value'
require_relative 'sound/meta'
require_relative 'sound/length'
require_relative 'sound/interval'
require_relative 'sound/phase'
require_relative 'sound/curve'
require_relative 'sound/decibels'
require_relative 'sound/numeric_sound_mixins'
require_relative 'sound/per_harmonic'
require_relative 'sound/tempo'
require_relative 'sound/arg_types'
require_relative 'sound/param'
require_relative 'sound/value_source'
require_relative 'sound/library'
require_relative 'sound/media_index'
require_relative 'sound/clock'
require_relative 'sound/gesture'
require_relative 'sound/source_mismatch'

require_relative 'sound/precision'

require_relative 'sound/version'
require_relative 'sound/tuning'
require_relative 'sound/internal'
require_relative 'sound/ctrl_c'
require_relative 'sound/color_policy'
require_relative 'sound/error_format'
require_relative 'sound/block_hints'
require_relative 'sound/render_progress'
require_relative 'sound/exit_close'
require_relative 'sound/starter'
require_relative 'sound/playable'
require_relative 'sound/io_methods'
require_relative 'sound/plot'
require_relative 'sound/plot_methods'
require_relative 'sound/playback_methods'
require_relative 'sound/fft_methods'
require_relative 'sound/gain_methods'
require_relative 'sound/window_methods'
require_relative 'sound/analysis_methods'
require_relative 'sound/generation_methods'
require_relative 'sound/midi_methods'
require_relative 'sound/midi_out_methods'
require_relative 'sound/scripting_methods'
require_relative 'sound/tap_tempo'
require_relative 'sound/sequence_methods'
require_relative 'sound/generative_methods'
require_relative 'sound/schedule_methods'
require_relative 'sound/arrangement_methods'
require_relative 'sound/form_methods'
require_relative 'sound/meta_methods'
require_relative 'sound/transport_methods'
require_relative 'sound/knob_methods'
require_relative 'sound/clock_methods'
require_relative 'sound/stage_methods'
require_relative 'sound/key_methods'
require_relative 'sound/bus_methods'
require_relative 'sound/sidechain_methods'
require_relative 'sound/cue_methods'
require_relative 'sound/rack'
require_relative 'sound/rack_methods'
require_relative 'sound/record_methods'
require_relative 'sound/multichannel_methods'
require_relative 'sound/warm_up_methods'
require_relative 'sound/envelope_methods'
require_relative 'sound/random_methods'
require_relative 'sound/live_methods'
require_relative 'sound/require_once'
require_relative 'sound/drum_methods'
require_relative 'sound/sq80_methods'
require_relative 'sound/struck_methods'
require_relative 'sound/boom_methods'
require_relative 'sound/bass808_methods'
require_relative 'sound/structure_methods'
require_relative 'sound/bar_stats_methods'
require_relative 'sound/genre_methods'
require_relative 'sound/sampler_methods'
require_relative 'sound/tracker'
require_relative 'sound/tracker_methods'
require_relative 'sound/dropout_methods'
require_relative 'sound/sysex_methods'
require_relative 'sound/surface_methods'
require_relative 'sound/bound_inputs'
require_relative 'sound/fit_patch'
require_relative 'sound/hand_tune'
require_relative 'sound/reference'
require_relative 'sound/help_autoload'

module MB
  # Convenience functions for making quick work of sound.
  #
  # Top-level namespace for the mb-sound library.
  module Sound
    # Most of the methods available in the CLI are defined in these separate
    # modules and incorporated here by extension.
    extend IOMethods
    extend PlotMethods
    extend PlaybackMethods
    extend FFTMethods
    extend GainMethods
    extend WindowMethods
    extend AnalysisMethods
    extend GenerationMethods
    extend MidiMethods
    extend MidiOutMethods
    extend ScriptingMethods
    extend SequenceMethods
    extend GenerativeMethods
    extend ScheduleMethods
    extend ArrangementMethods
    extend FormMethods
    extend MetaMethods
    extend TransportMethods
    extend KnobMethods
    extend ClockMethods
    extend StageMethods
    extend KeyMethods
    extend BusMethods
    extend SidechainMethods
    extend CueMethods # after ArrangementMethods (its #launch calls super)
    extend RackMethods
    extend RecordMethods
    extend MultichannelMethods
    extend TuningMethods
    extend WarmUpMethods
    extend EnvelopeMethods
    extend RandomMethods
    extend LiveMethods
    extend DrumMethods
    extend SQ80Methods
    extend StruckMethods
    extend BoomMethods
    extend Bass808Methods
    extend StructureMethods
    extend BarStatsMethods
    extend GenreMethods
    extend SamplerMethods
    extend TrackerMethods
    extend DropoutMethods
    extend SysExMethods
    extend SurfaceMethods
    extend BoundInputs
    extend HelpAutoload

    # Speed of sound for wavelength calculations, in meters per second.
    SPEED_OF_SOUND = 343.0

    # Allows retrieving a Note by name using e.g. MB::Sound::A4 (or just A4 in
    # the interactive CLI).  A new Note object is created each time to allow
    # for modifications to old Notes and changes in global tuning.
    #
    # Other missing constants (a typo'd TV_BARS in a song script) raise the
    # usual NameError with did_you_mean suggestions.  Before fixes-12
    # (2026-10-14) the NameError was raised while rescuing the Note's
    # ArgumentError, so Ruby printed "Invalid note name format TV_BARS" as
    # its cause.
    def self.const_missing(name)
      return super unless defined?(MB::Sound::Note) && name != :Note && MB::Sound::Note.name?(name)

      MB::Sound::Note.new(name)
    end
  end

  # S is a shortcut for Sound
  S = Sound
end

require_relative 'sound/buffer_helper'
require_relative 'sound/circular_buffer'
require_relative 'sound/delay_line'
require_relative 'sound/quiet_run'
require_relative 'sound/node_traits'
require_relative 'sound/wavetable'
require_relative 'sound/plan'
require_relative 'sound/graph_node'
require_relative 'sound/unsaid'
require_relative 'sound/envelope'
require_relative 'sound/sq80'
require_relative 'sound/struck'
require_relative 'sound/boom'
require_relative 'sound/bass808'
require_relative 'sound/graph_node_input'

require_relative 'sound/midi'
require_relative 'sound/surface'
require_relative 'sound/controls'
require_relative 'sound/b_control'
require_relative 'sound/timeline_interpolator'

require_relative 'sound/ffmpeg_log'
require_relative 'sound/io_base'
require_relative 'sound/io_input'
require_relative 'sound/io_output'
require_relative 'sound/ffmpeg_input'
require_relative 'sound/example_sounds'
require_relative 'sound/ffmpeg_output'
require_relative 'sound/null_input'
require_relative 'sound/null_output'
require_relative 'sound/concealment'
require_relative 'sound/device_output'
require_relative 'sound/device_output/queue_rule'
require_relative 'sound/device_output/dropout_log'
require_relative 'sound/device_output/jack_routes'
require_relative 'sound/jack'
require_relative 'sound/pipewire'
require_relative 'sound/device_report'
require_relative 'sound/render_priority'
require_relative 'sound/device_input'
require_relative 'sound/reconnector'
require_relative 'sound/loopback'
require_relative 'sound/array_input'
require_relative 'sound/input_buffer_wrapper'
require_relative 'sound/output_buffer_wrapper'
require_relative 'sound/background_output'

require_relative 'sound/band_limit'
require_relative 'sound/tone/state'
require_relative 'sound/tone'
require_relative 'sound/pitch'
require_relative 'sound/note'
require_relative 'sound/octave_fold'
require_relative 'sound/scale'
require_relative 'sound/musical_key'
require_relative 'sound/sequence'
require_relative 'sound/graph_node/tape_echo' # (after Sequence: its presets use musical lengths)
require_relative 'sound/generative'
require_relative 'sound/midi/streams'
require_relative 'sound/generative/key_follow' # (a MIDI::Param; gen-ux-1)
require_relative 'sound/notes'
require_relative 'sound/synth'
require_relative 'sound/signal_events' # (a MIDI::Source of graph nodes)
require_relative 'sound/midi/out_node'
require_relative 'sound/midi/destination'
require_relative 'sound/drums'
require_relative 'sound/sampler'
require_relative 'sound/granular'
require_relative 'sound/session'
require_relative 'sound/render_window/ends'
require_relative 'sound/playback_end'
require_relative 'sound/take'
require_relative 'sound/arrangement/arm_state'
require_relative 'sound/arrangement/recording'
require_relative 'sound/arrangement/wires'
require_relative 'sound/arrangement/patch_check'
require_relative 'sound/arrangement/clip_matrix'
require_relative 'sound/arrangement'
require_relative 'sound/arrangement/cue'
require_relative 'sound/arrangement/literal_binding'
require_relative 'sound/arrangement/instrument'
require_relative 'sound/arrangement/track_knobs'
require_relative 'sound/arrangement/fx'
require_relative 'sound/arrangement/build_knobs'
require_relative 'sound/arrangement/build_copies'
require_relative 'sound/arrangement/keys'
require_relative 'sound/arrangement/one_synth'
require_relative 'sound/arrangement/slur_hint'
require_relative 'sound/form'
require_relative 'sound/midi/export' # (MIDI files of clips, songs, and takes; after Take, Form, Drums)

require_relative 'sound/stage'
require_relative 'sound/plot_output'
require_relative 'sound/filter'
require_relative 'sound/loudness'
require_relative 'sound/mastering'
require_relative 'sound/mastering/chain_effect'
require_relative 'sound/mastering/targeting'
require_relative 'sound/mastering/codec_peaks'
require_relative 'sound/mastering/match'
require_relative 'sound/analysis'
require_relative 'sound/reverb_match'
require_relative 'sound/structure'
require_relative 'sound/structure/capture'
require_relative 'sound/bar_stats'
require_relative 'sound/noise'
require_relative 'sound/processing_matrix'
require_relative 'sound/softest_clip'
require_relative 'sound/shaper'
require_relative 'sound/haas_pan'
require_relative 'sound/latency_probe'
require_relative 'sound/dropout_probe'

require_relative 'sound/window'
require_relative 'sound/window_reader'
require_relative 'sound/window_writer'
require_relative 'sound/fft_writer'
require_relative 'sound/multi_writer'
require_relative 'sound/process_reader'

require_relative 'sound/io_logger'

# Clips and grids keep the instrument they play on through every transform
# (see Sequence::PlayedBy); after everything that adds clip methods, before
# the recipe recorders wrap them
[MB::Sound::Sequence::Clip, MB::Sound::Sequence::Seq, MB::Sound::Sequence::Kit].each { |c| MB::Sound::Sequence::PlayedBy.carry!(c) }
# ... and the clock they play on (see Sequence::Clocked)
[MB::Sound::Sequence::Clip, MB::Sound::Sequence::Seq].each { |c| MB::Sound::Sequence::Clocked.carry!(c) }
# ... and the key they are written in (see Sequence::Keyed)
[MB::Sound::Sequence::Clip, MB::Sound::Sequence::Seq].each { |c| MB::Sound::Sequence::Keyed.carry!(c) }

# Records the DSL calls that build graphs (GraphNode#to_ruby); loads last so
# every DSL method exists
require_relative 'sound/graph_node/recipe'
MB::Sound::GraphNode::Recipe.install!
require_relative 'sound/graph_io'
require_relative 'sound/demo_methods'
require_relative 'sound/genre'
# The demo songs' generators (L.gen, L.flow; the genre templates' are in genre/)
require_relative 'sound/library/generators/shipped'

# The terminal UI (`ui`, `pane`, `layout`): a dashboard band above the console
require_relative 'sound/ui'
require_relative 'sound/player'
require_relative 'sound/midi_viewer'
require_relative 'sound/sound_splitter'
require_relative 'sound/input_recorder'
require_relative 'sound/terminal_info'
require_relative 'sound/debug_methods'
require_relative 'sound/table'
MB::Sound::Param.install_value_in!

# The command context (session-core-1, arch-session section 5): who issued
# the commands running on a thread, and when, is one frozen
# Session::Context instead of eight thread-local keys; other thread-local
# settings go through Internal.with_local, and every thread-local key is
# listed here with what it holds, so a new one is a decision (provenance
# belongs in Session::Context).
RSpec.describe(MB::Sound::Session::Context, :aggregate_failures) do
  let(:session_class) { MB::Sound::Session }
  let(:a) { session_class.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new, realtime: false) }
  let(:b) { session_class.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new, realtime: false) }

  after do
    a.close
    b.close
  end

  # key => what it holds
  keys = {
    mb_sound_context: 'Session::Context: who issued the commands running on this thread, and when',
    mb_implied_key: 'Sequence::Keyed.implying: the key clips made without one are written in while a document loads (GraphIO::Loader) or a genre template builds',
    mb_sound_midi_zero_based: 'MIDI::Channel.zero_based: channel arguments read 0-based while an old take\'s line replays',
    mb_sound_span: 'the span a Session renders on this thread (Session.span; render path)',
    mb_sound_plan_deferral: 'the plan rebuild deferral of the render (render path)',
    mb_sound_render_session: 'the Session whose render thread this is (Session::Reconnect: a write to a gone output ends the thread there)',
    mb_sound_shared_curves: 'Curve::Handles.sharing: the points of drawn curves that a unison\'s copies share while its block runs',
    mb_sound_tee_new_branches: 'Tee.collect_branches: branches made while building',
    mb_sound_one_trace: 'Internal.one_trace: the creation trace of everything a step makes (a container adopting a sound, a warm-up)',
    mb_sound_tee_kept: 'Tee.keeping_destroyed: branches a live cable\'s writer dropped, destroyed once no plan reads them',
    mb_sound_plan_changes_as: 'Plan.changes_as: structural changes a live cable\'s writer makes, announced as the kind its caller gives',
    mb_sound_build_reads: 'Arrangement::BuildKnobs#reading_build_knobs: the build knobs a track\'s new build reads',
    mb_sound_warming_for: 'Warming#warm: the session a warm-up thread warms for (its render lock raises there: Changes::RenderLock)',
    mb_sound_warm_stop: 'Warming#finish_later: set on a warm-up thread whose change went on without it; it ends before its next round',
    mb_sound_building: 'Tee.building: the voice whose block runs (Tee#owner)',
    mb_sound_port_bring: 'GraphNode::Port.bring: rates set from inside a container',
    mb_sound_tee_rate_pins: 'Tee.pin_rates: branches resampled out of an oversample region',
    mb_sound_inspecting: 'GraphNode::Inspect: no nested one-line inspects',
    mb_sound_pry_command: 'the running Pry command, for the pager',
    mb_steer_origin: 'Generative::Steer.origin while a ClipSource reads (render path)',
    mb_steer_reader: 'Generative::Steer: the ClipSource reading, for where it decides (#decided_at; render path)',
    mb_steer_pregen: 'Generative::Steer.pregenerating: the epoch and values of a pass making a clip\'s first reads ahead (Clip#pregenerate)',
    sound_io_log_depth: 'nesting depth of sound I/O logs',
    mb_sound_ui_repl: 'the UI REPL host on its thread',
    mb_sound_clamp_notes: 'the notes of knob turns limited to their ranges, while a screen runs a pane\'s turn line (UI::Tiles#run_turn_line)',
    mb_sound_ui_tiles: 'the tiles screen on its thread',
    mb_sound_meter_run: 'UI::Canvas#meter: the reused String of a meter\'s color runs (the painter allocates nothing per meter)',
    mb_sound_shown_value: 'UI::KnobTurns#shown_value: the reused [value, turning] pair its callers take apart at once (rows ask every frame)',
    mb_sound_live:'a live thread (the painter): Library::Index#document_entries hands it the last scan and rescans on a thread of its own',
    mb_sound_rack_applications: 'racks being applied (nested), for their ports',
    mb_sound_preview_slack: 'the sound-design preview worker pacing state',
    mb_sound_preview_frames: 'the sound-design preview worker frame source',
    mb_sound_render_lives: 'the RENDER pane\'s Plot::Live per drawn area on the thread that draws a render\'s pictures (its worker)',
    mb_sound_drive_mode: 'Filter::FourPole.with_drive_mode: where the drive of filters built in the block sits unless they say',
    mb_sound_echo_dry: 'DelayMethods.with_echo_dry: the dry level of delays with feedback: built in the block unless they say',
    mb_sound_mixer_ring: 'Mixer.with_ring: how sums built in the block end',
    mb_sound_plain_operands: 'MapNode.plain_operands: operators in the block build today\'s Multiplier and Mixer even at the console',
    mb_sound_knob_operands: 'MapNode.knob_operands: operators in the block build map nodes and strips as at the console',
    mb_sound_bound_document_params: 'Arrangement::LiteralBinding: bound graph document params',
    mb_wavetable_shape: 'wavetable shape cache of this thread',
    mb_sound_synth_lane: 'Synth.with_lane: the lane a voice block builds',
    mb_sound_container: 'Session::Container.adopting: the container a track\'s patch builds in (it adopts the graph the patch returns)',
    mb_sound_waiting_synths: 'Session::Container.adopting: the Synths built in a patch, waiting for its finished graph (Container.wait)',
    mb_sound_reach_clips: 'Sampler::Reach.covering: clips a carrying rebuild\'s drum kits cover too',
    mb_sound_prime_realtime: 'Session#add around GraphNodeInput#prime: true for a realtime Session (SamplerVoice#prime_render builds every level)',
    mb_sound_script_declarations: 'ScriptRunner.declarations_of: the script being scanned',
    mb_sound_recipe: 'GraphNode::Recipe recording state',
    mb_sound_recipe_unlisted: 'GraphNode::Recipe.unlisted: a voice block that runs again for voices that join (Synth::Growth), not noted with its first runs',
    mb_sound_tee_parking: 'GraphNode::Tee.parked: the branches a voice being built made on Tees that play, set aside until it joins',
    mb_sound_synth_count_read: 'Synth.count_read?: whether the voice block that runs now made values from how many voices there are (per_voice(range))',
    mb_sound_plan_change_kind: 'Plan.changes_as: what the graph changes made in its block mean to the plans that run (a cable\'s: they follow it, or gather new inputs)',
    mb_sound_quiet_seconds: 'DelayMethods.quiet_seconds: no deprecation warning',
    mb_sound_loading_set: 'GraphIO#preset: a loading set\'s bindings don\'t each say that their input isn\'t here (BoundInputs says it once)',
    mb_sound_knobs_as_edited: 'GraphNode::Knob.as_edited: a save or print reads the edits COMPARE put aside',
    mb_sound_comparing: 'SoundEdits#set_edit: COMPARE turns a build knob itself, which is no turn of his',
    mb_sound_devices_unsaid: 'NoDevices.unsaid: a set read back opens no MIDI device, without saying so for each',
    mb_sound_reads_file: 'NoDevices.reading: a process that only reads a file (ffmpeg) may start where devices are shut',
    mb_sound_quiet_levels: 'Decibels.quietly: no above-full-scale warnings',
    mb_sound_mastering: 'Mastering.building: trims and captured presets',
    mb_sound_knob_landings: 'Arrangement::TrackKnobs.deferring: knob values an instrument change turns at its launch point',
    mb_sound_new_sound: 'Session::Sounds#with_new_sound: the sound built aside for a track, whose knobs its names mean there',
    mb_sound_names_mean: "Session::Sounds#heard_view, #meant, #names_at: which sound's knobs the names under a track mean (the newest's; :heard; a position)",
    mb_sound_specs_ahead: "Session::SoundEdits#start_ahead: the kinds and ranges a track's new patch gives knobs there already, until they land with it",
    mb_sound_knob_reset: 'Arrangement::TrackKnobs.resetting: another document\'s graph starts every reused knob at its own value',
    mb_sound_owned_knobs: 'Arrangement::TrackKnobs.owning: the knobs a loading set document\'s knob lines made, the user\'s while it loads (never dropped or reset by its track lines)',
    mb_sound_declaring: 'Arrangement::TrackKnobs.declaring: which params of the instrument building each knob given to it is',
    mb_sound_knobs_made: 'Arrangement::TrackKnobs.collecting: the knobs a track\'s new patch makes or reuses while it builds (kept by the drop of unread knobs)',
    mb_sound_insert_reset: 'Arrangement::TrackKnobs.insert_resetting: the insert knob names an effect new in its place starts at its values',
    mb_sound_insert_build: 'Arrangement::Fx.for_track: [track, Session, its insert links] while the chain builds, for the knobs its blocks read once (TrackKnobs.note_build_read)',
    mb_sound_fx_track: 'Arrangement::Fx.for_track: [track, Session, its insert links] while a track\'s effect chain builds',
    mb_sound_generator_homes: 'Library::Generators.with_homes: the defaults of the generator params moving params steer, while an entry builds (motifs density home)',
    mb_sound_hands_build: "Session::Hands.building: the build of a track's graph, whose clip sources get its keys",
    mb_sound_old_strikes: 'Library::Former.holding: an older set or file loading, whose touching notes don\'t strike (Former.holds?)',
    mb_sound_reverb_makeup: 'GraphNode::Reverb.with_makeup: an older set loading, whose reverbs play at their networks\' own level (or a newer one inside an old take)',
    mb_sound_reverb_marks: 'GraphNode::Reverb::OldLevels.in_document: a document being written, whose old reverbs are marked until its `graph` line says them',
    mb_sound_held_build: 'Library::Former.building: a sound whose `with` holds its envelopes through touching notes, for its level then (Former.held?)',
    mb_sound_curve_walk: 'Curve::Points#walk: a buffer of its own for each thread (curves are shared)',
    mb_param_peek: 'MIDI::Param.peek: reads that decide nothing',
    mb_sound_color_text: 'ColorPolicy.with_color: text made for the tiled screen\'s page pane keeps its colors whatever the output',
    scene_profile: 'bin/scene_profile.rb measurements',
    mb_sound_output_quiet: 'Take::Output.quiet: what this thread prints is not kept with the take (UI frames, the live scope, nested warning hooks)',
  }.freeze

  it 'lists every thread-local key in lib/, bin/, and gems/ with what it holds' do
    root = File.expand_path('../../../../..', __dir__)
    found = Dir.glob(File.join(root, '{lib,bin,gems/*/lib}/**/*.rb')).flat_map { |f|
      File.read(f).scan(/Thread\.current\[:(\w+)\]|with_local\(:(\w+)/).flatten.compact
    }.uniq.map(&:to_sym)
    expect(found - keys.keys).to eq([]), 'new thread-local keys: list them here (a command\'s provenance goes in Session::Context instead)'
    expect(keys.keys - found).to eq([]), 'keys no longer used: remove them from the list'
  end

  it 'sets only its own fields while a block runs, and puts them back' do
    session_class.with_context(session: a, time: 3r, source: :schedule) do
      expect(session_class.context.session).to equal(a)
      session_class.with_context_fields(deadline: [a, 'bar 2']) do
        session_class.with_context(session: b) do
          c = session_class.context
          expect([c.session, c.time, c.source, c.deadline]).to eq([b, nil, nil, [a, 'bar 2']])
        end
        expect(session_class.context.time).to eq(3r)
      end
      expect(session_class.context.deadline).to be_nil
      expect(session_class.current).to equal(a)
    end
    expect(session_class.context.session).to be_nil
  end

  it 'puts fields back when the block raises' do
    expect { session_class.with_context(session: a) { raise 'x' } }.to raise_error('x')
    expect(session_class.context.session).to be_nil
  end

  it 'answers the logical time and source per Session: a replayed line, else a scheduled block' do
    session_class.with_context(session: a, time: 2r, source: :replay) do
      expect(session_class.context.now_for(a)).to eq(2r)
      expect(session_class.context.now_for(b)).to be_nil
      session_class.with_perform(session: a, forced: [5r], now: 4r, source: :replay) do
        c = session_class.context
        expect(c.now_for(a)).to eq(4r)
        expect(c.time_for(a)).to eq(2r)
        expect(c.source_for(a)).to eq(:replay)
        expect(c.replaying?).to be(true)
        expect(c.forced.shift).to eq(5r)
        session_class.with_perform(source: :undo) do
          expect(session_class.context.source_for(a)).to eq(:undo)
          expect(session_class.context.now_for(a)).to eq(4r)
        end
      end
      expect(session_class.context.source_for(a)).to eq(:replay) # (the issuing context's)
      expect(session_class.context.source_for(b)).to eq(:replay)
    end
    expect(session_class::Context::NONE.source_for(a)).to eq(:console)
    expect(a.now).to eq(a.transport.position)
  end

  it 'refuses settings it does not have' do
    expect { session_class.with_perform(line: 3) {} }.to raise_error(ArgumentError, /line/)
    expect { session_class.with_context(transport: a.transport) {} }.to raise_error(ArgumentError)
  end

  it 'prints only the fields that are set' do
    session_class.with_context(session: a, time: 1r) do
      expect(session_class.context.inspect).to eq("#<Session::Context session: #{a.inspect}, time: (1/1)>")
    end
  end

  it 'restores a thread-local setting with Internal.with_local' do
    expect(MB::Sound::Internal.with_local(:mb_param_peek, true) { MB::Sound::MIDI::Param.peeking? }).to be(true)
    expect(MB::Sound::MIDI::Param.peeking?).to be(false)
  end
end

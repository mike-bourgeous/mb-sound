require_relative '../../../support/boundary_check'

# The audio and MIDI I/O layer as a possible gem ("mb-audio-io";
# tests-gems.md B2/B3, the maintainer's D4 = option 2 on 2026-10-30: a
# guard first, nothing moved).  Its C (fast_audio with miniaudio and the
# JACK client, fast_midi with RtMidi) includes nothing from mb-sound; MIDI's
# I/O comes along because JACK MIDI shares the audio client (one client per
# process).  The Ruby reads the mb-sound names in ADAPTERS today; any other
# crossing fails here (spec/support/boundary_check.rb has the rules).
module AudioIOBoundary
  FILES = (
    %w[array_input background_output concealment device_input device_output exit_close ffmpeg_input ffmpeg_log ffmpeg_output
       input_buffer_wrapper output_buffer_wrapper io_base io_input io_output jack null_input null_output device_output/queue_rule device_output/dropout_log reconnector].map { |f| "mb/sound/#{f}.rb" } +
    %w[event event_log source file_source live_source input output connection_wait ports virtual_input midi_file control_map realtime_reader tempo_map bridge].map { |f| "mb/sound/midi/#{f}.rb" }
  ).freeze

  EXT_DIRS = %w[ext/mb/sound/fast_audio ext/mb/sound/fast_midi].freeze

  # Libraries the files may require (the standard library and gems).
  REQUIRES = %w[set json time shellwords forwardable tempfile builder midilib socket tmpdir].freeze
  # Constants of those libraries, loaded only when used.
  EXTERNAL = %w[Builder].freeze

  # The crossings of today, by what an extraction would do with them.
  ADAPTERS = {
    'inputs are graph nodes: a gem would give plain readers, mb-sound would wrap them in nodes' => [
      'mb/sound/array_input.rb: GraphNode', 'mb/sound/array_input.rb: GraphNode::IOSampleMixin',
      'mb/sound/device_input.rb: GraphNode', 'mb/sound/device_input.rb: GraphNode::IOSampleMixin',
      'mb/sound/input_buffer_wrapper.rb: GraphNode', 'mb/sound/input_buffer_wrapper.rb: GraphNode::IOSampleMixin',
      'mb/sound/io_input.rb: GraphNode', 'mb/sound/io_input.rb: GraphNode::IOSampleMixin',
      'mb/sound/null_input.rb: GraphNode', 'mb/sound/null_input.rb: GraphNode::IOSampleMixin',
      'mb/sound/output_buffer_wrapper.rb: GraphNode', 'mb/sound/output_buffer_wrapper.rb: GraphNode::IOSampleMixin',
      'mb/sound/midi/source.rb: GraphNode::Nameable', 'mb/sound/midi/source.rb: GraphNode::Traversable',
    ],
    'small value and buffer types the gem would take along or replace' => [
      'mb/sound/input_buffer_wrapper.rb: CircularBuffer', 'mb/sound/output_buffer_wrapper.rb: CircularBuffer',
      'mb/sound/concealment.rb: Length::Samples', 'mb/sound/midi/live_source.rb: Length',
      # (midi-one-based-1: the 1-based channel and program edge, plain Ruby)
      'mb/sound/midi/event.rb: Channel', 'mb/sound/midi/event.rb: Program',
      'mb/sound/midi/file_source.rb: Channel', 'mb/sound/midi/midi_file.rb: Channel',
    ],
    'process starts through the process starter (spawner-1): the gem would take Starter along (plain Ruby, no mb-sound in its process)' => [
      'mb/sound/ffmpeg_input.rb: Starter', 'mb/sound/io_base.rb: Starter',
    ],
    'port lists for people (grouped by device, theme colors, terminal widths; midi-port-list-1): a gem would raise with the Port rows and print plain names, mb-sound would group and color them' => [
      'mb/sound/midi/ports.rb: Listing', 'mb/sound/midi/input.rb: Ports::Listing', 'mb/sound/midi/input.rb: ColorPolicy',
    ],
    "the bin/midi scripts' Ctrl-C promise (midi-ctrl-c-1): a gem would leave \"Ctrl-C quits\" to its callers, mb-sound's scripts add it inside MB::Sound::CtrlC.quits" => [
      'mb/sound/midi/input.rb: CtrlC',
    ],
    "a process that opens no devices (NoDevices, save-reads-back-1: a save's check makes the set again in one): a gem would take NoDevices along, which shuts its own two native modules, sockets, and process starts (plain Ruby)" => [
      'mb/sound/ffmpeg_input.rb: NoDevices', 'mb/sound/midi/bridge.rb: NoDevices', 'mb/sound/midi/input.rb: NoDevices',
    ],
    "mb-sound's Internal helpers (quiet_stderr and friends)" => [
      'mb/sound/device_output.rb: Internal', 'mb/sound/midi/input.rb: Internal',
      # (midi-port-list-1: event logs never replace a file, Internal.create_free;
      # the header's git commit, Internal.git_head)
      'mb/sound/midi/event_log.rb: Internal', 'mb/sound/midi/realtime_reader.rb: Internal',
    ],
    'MIDI parts that stay in mb-sound (events transposed by transforms, note lists, streams, Param-based control specs)' => [
      'mb/sound/midi/event.rb: Transform::Steps', 'mb/sound/midi/event.rb: Transform::Transpose',
      'mb/sound/midi/file_source.rb: NoteList', 'mb/sound/midi/midi_file.rb: NoteList',
      'mb/sound/midi/realtime_reader.rb: Stream', 'mb/sound/midi/control_map.rb: ControlSpec',
      # (midi-stack-1: a decoded parameter's Event#to_s is the monitor's one
      # parameter text; an extraction would give Event a plainer to_s)
      'mb/sound/midi/event.rb: EventFormat',
      # (midi-port-list-1: an event log's convenience fields are the
      # monitor's columns; a replayed log's notes are a NoteList)
      'mb/sound/midi/event_log.rb: EventFormat', 'mb/sound/midi/event_log.rb: EventFormat::NOTES',
      'mb/sound/midi/event_log.rb: NoteList',
    ],
  }.freeze

  def self.crossings(files = FILES) = BoundaryCheck.crossings(files, ext_dirs: EXT_DIRS, requires: REQUIRES, external: EXTERNAL)
end

RSpec.describe('audio and MIDI I/O boundary') do
  it 'reads only the mb-sound names listed in ADAPTERS' do
    found = AudioIOBoundary.crossings
    listed = AudioIOBoundary::ADAPTERS.values.flatten
    new_ones = found.reject { |c| listed.include?(c.key) }
    gone = listed - found.map(&:key)
    expect(new_ones.map(&:to_s)).to eq([]), "the audio/MIDI I/O layer reaches into mb-sound (add an adapter on mb-sound's side, or list it in ADAPTERS with what an extraction would do):\n#{new_ones.join("\n")}"
    expect(gone).to eq([]), "ADAPTERS lists crossings that are gone; remove them:\n#{gone.join("\n")}"
  end

  it "keeps its C free of mb-sound's shared headers" do
    sources = AudioIOBoundary::EXT_DIRS.flat_map { |d| Dir[File.join(BoundaryCheck::ROOT, d, '**', '*.{c,h}')] }
    expect(sources.length).to be > 3
    shared = sources.select { |f| File.read(f, encoding: 'binary').match?(/#include\s+"[^"]*(mb_ext_helpers|\.\.\/include\/)/) }
    expect(shared.map { |f| f.delete_prefix("#{BoundaryCheck::ROOT}/") }).to eq([])
  end

  it 'would catch a new reference to mb-sound' do
    path = tmp_path('io_probe.rb')
    File.write(path, "module MB; module Sound; class DeviceOutput; def f = Session.current || MB::Sound.live_error(x); end; end; end\n")
    found = AudioIOBoundary.crossings(AudioIOBoundary::FILES + [path]).select { |c| c.file.end_with?('io_probe.rb') }
    expect(found.map(&:name)).to contain_exactly('Session', 'MB::Sound.live_error')
  end
end

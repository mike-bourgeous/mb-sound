require 'mkmf'

# RtMidi 6.0.0 (vendored C++: RtMidi.cpp, rtmidi_c.cpp) with the MIDI
# backends available at build time: CoreMIDI on macOS (system frameworks,
# nothing to install); the ALSA sequencer on Linux (libasound2-dev), plus
# RtMidi's JACK MIDI when JACK headers are available (only used by specs).
if RUBY_PLATFORM =~ /darwin/
  $defs << '-D__MACOSX_CORE__'
  $LDFLAGS << ' -framework CoreMIDI -framework CoreAudio -framework CoreFoundation'
  $libs << ' -lc++'
else
  unless have_header('alsa/asoundlib.h') && have_library('asound', 'snd_seq_open')
    raise 'ALSA headers not found; please install libasound2-dev'
  end
  $defs << '-D__LINUX_ALSA__'

  # Optional: MB::Sound's JACK MIDI goes through fast_audio's shared JACK
  # client (loaded at run time), not RtMidi; RtMidi's JACK API only serves
  # the specs as an outside JACK client.
  if have_header('jack/jack.h') && have_library('jack', 'jack_client_open')
    $defs << '-D__UNIX_JACK__'
    $defs << '-DJACK_HAS_PORT_RENAME' if have_func('jack_port_rename', 'jack/jack.h')

    # RtMidi's own build defines HAVE_SEMAPHORE where semaphore.h exists.
    # Without it, MidiOutJack::closePort unregisters the port while the
    # client's process callback may be using it, which crashed libjack's
    # process thread in about one of ten JACK spec runs under load
    # (jack_midi_clear_buffer on the unregistered port); with it, closePort
    # first waits (up to 1 s) for a process cycle to finish.
    $defs << '-DHAVE_SEMAPHORE' if have_header('semaphore.h')
  end

  $libs << ' -lstdc++'
end

have_library('pthread')

# The read into a reused Array, shared with fast_audio's JACK MIDI input
# (mb_midi_read.h)
$INCFLAGS << " -I#{File.expand_path('../include', __dir__)}"

# Drop libraries Ruby's own LIBS already has (e.g. -lpthread, and -lc++ on
# macOS), which macOS's ld warns about as duplicates.
$libs = ($libs.split.uniq - $LIBS.split).join(' ')

# RtMidi's own C++ shows -Wall -Wextra warnings but isn't held to -Werror,
# so new compiler or SDK warnings in vendored code never break the build;
# only the wrapper (fast_midi.c) is held to -Werror.
$CXXFLAGS = "#{$CXXFLAGS} -std=c++11 -O2 -Wall -Wextra"

# RtMidi's CoreMIDI send uses a variable-length array (a clang extension in
# C++; harmless), which clang 18+ warns about.  Older compilers don't know
# the flag, so add it only if it compiles.
vla_flag = '-Wno-vla-cxx-extension'
$CXXFLAGS << " #{vla_flag}" if try_compile('int main(void) { return 0; }', "-Werror #{vla_flag}")

# RtMidi.cpp is compiled inside rtmidi_build.cpp (with a JACK teardown
# helper that needs RtMidi's private data; the vendored file stays
# unmodified), so it isn't listed as a source of its own.
$srcs = %w[fast_midi.c rtmidi_c.cpp rtmidi_build.cpp]
$objs = $srcs.map { |f| f.sub(/\.(c|cpp)\z/, '.o') }

# -fno-builtin-pow: clang (macOS) turns pow(2.0, x) into exp2(x) and pow(10.0,
# x) into exp10(x), which round some results differently from the pow
# that Ruby's ** and the kernels' Ruby mirrors call (c_extensions.md).
with_cflags("#{$CFLAGS} -O2 -ggdb3 -Wall -Wextra -Werror -Wno-unused-parameter -fno-builtin-pow #{ENV['EXTRACFLAGS']} -std=gnu11") do
  create_makefile('mb/sound/fast_midi')
end

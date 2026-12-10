require 'mkmf'

# This require line ensures that the narray gem spec is loaded when installing this extension
require 'numo/narray'

# Used numo-pocketfft as a reference for finding narray.h
# https://github.com/yoshoku/numo-pocketfft/blob/1ab489b165d4cde06b6d3a443ed9bfbc8e5c69d0/ext/numo/pocketfft/extconf.rb
# https://stackoverflow.com/questions/9322078/programmatically-determine-gems-path-using-bundler
na = Gem.loaded_specs['numo-narray-alt'] || Gem.loaded_specs['numo-narray']
raise "Could not find the numo-narray Gem; try running with Bundler" if na.nil?
raise 'Could not find narray.h' unless find_header('numo/narray.h', File.join(na.extension_dir, 'numo'))

# miniaudio (vendored in miniaudio.h) loads its audio backends (CoreAudio on
# macOS; PulseAudio, ALSA, and JACK on Linux) at runtime, so no audio
# packages are needed to build.  It needs threads, math, and dlopen.
have_library('pthread')
have_library('m')
have_library('dl')

# Resampling to the device's rate (also used by fast_resample)
raise 'libsamplerate not found; please install libsamplerate0-dev' unless have_library('samplerate', 'src_new')

# The render thread's realtime call, shared with fast_latency
# (mb_thread_sched.h)
$INCFLAGS << " -I#{File.expand_path('../include', __dir__)}"

# gnu11 for C11 atomics in the ring buffer
# -fno-builtin-pow: clang (macOS) turns pow(2.0, x) into exp2(x) and pow(10.0,
# x) into exp10(x), which round some results differently from the pow
# that Ruby's ** and the kernels' Ruby mirrors call (c_extensions.md).
with_cflags("#{$CFLAGS} -O3 -ggdb3 -Wall -Wextra -Werror -Wno-unused-parameter -fno-builtin-pow #{ENV['EXTRACFLAGS']} -std=gnu11") do
  create_makefile('mb/sound/fast_audio')
end

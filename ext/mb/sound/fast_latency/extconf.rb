require 'mkmf'

# A system latency probe (see fast_latency.c): pthreads only, no NArray; one
# shared header (mb_thread_sched.h: the Linux realtime call it shares with
# the Session's render thread).  C11 for stdatomic.h (the lock-free ring and
# counters).  Linux needs librt for clock_nanosleep on older glibc (a no-op
# on newer).
have_library('pthread')
have_library('rt', 'clock_nanosleep') unless RUBY_PLATFORM.include?('darwin')

$INCFLAGS << " -I#{File.expand_path('../include', __dir__)}"

# -fno-builtin-pow: clang (macOS) turns pow(2.0, x) into exp2(x) and pow(10.0,
# x) into exp10(x), which round some results differently from the pow
# that Ruby's ** and the kernels' Ruby mirrors call (c_extensions.md).
with_cflags("#{$CFLAGS} -O2 -ggdb3 -Wall -Wextra -Werror -Wno-unused-parameter -fno-builtin-pow #{ENV['EXTRACFLAGS']} -std=c11") do
  create_makefile('mb/sound/fast_latency')
end

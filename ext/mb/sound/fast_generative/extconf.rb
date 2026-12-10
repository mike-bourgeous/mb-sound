require 'mkmf'

# No NArray or shared headers: the dice work on Ruby Integers, Symbols,
# Strings, Rationals, and Arrays of Floats.

# -ffp-contract=off: specs compare #pick's compensated sum with its Ruby
# mirror (MB::Sound::Generative::Dice, mode :ruby) and with Array#sum for
# exact equality, so clang (the default on macOS) must not fuse multiplies
# and adds into FMAs.
# -fno-builtin-pow: clang (macOS) turns pow(2.0, x) into exp2(x) and pow(10.0,
# x) into exp10(x), which round some results differently from the pow
# that Ruby's ** and the kernels' Ruby mirrors call (c_extensions.md).
with_cflags("#{$CFLAGS} -O3 -ggdb3 -Wall -Wextra -Werror -Wno-unused-parameter -fno-builtin-pow #{ENV['EXTRACFLAGS']} -ffp-contract=off -std=c99 -D_XOPEN_SOURCE -D_ISOC99_SOURCE -D_GNU_SOURCE") do
  create_makefile('mb/sound/fast_generative')
end

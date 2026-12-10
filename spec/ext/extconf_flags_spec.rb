# Compiler flags every extension shares (native-spec-fixes-1): C kernels
# match their Ruby mirrors exactly (kernels.md), so the compiler may not
# swap a libm call for another function.  clang, the compiler on macOS,
# turns pow(2.0, x) into exp2(x) and pow(10.0, x) into exp10(x) unless told
# otherwise, and those round some results differently from pow, which
# Ruby's ** calls: natively on macOS the envelope kernel's state differed
# from its mirror's in one of 300 random trials.
RSpec.describe('C extension compiler flags') do
  it 'keeps pow a call to pow in every extension (-fno-builtin-pow)' do
    root = File.expand_path('../..', __dir__)
    files = Dir[File.join(root, 'ext/**/extconf.rb')]
    expect(files.length).to be > 20
    missing = files.reject { |f| File.read(f).match?(/with_cflags\(.*-fno-builtin-pow/) }.map { |f| f.delete_prefix("#{root}/") }
    expect(missing).to eq([]), "add -fno-builtin-pow to with_cflags in: #{missing.join(', ')}"
  end
end

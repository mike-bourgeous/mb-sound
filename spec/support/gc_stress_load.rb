# A C extension loaded while the GC runs at every allocation, in a Ruby of its
# own: an Init_ function that keeps a Ruby object where the GC doesn't look (a
# C static that isn't registered) crashes here every time, and once in a while
# in normal runs (fast_resample's converter hashes did).
#
#     include_examples 'loading under GC stress', 'fast_delay', 'MB::Sound::FastDelay.respond_to?(:read)'
#
# +prints+ is Ruby whose value(s) the script prints at its end, and +want+ those
# lines.  +requires+ load before the stress starts; +stressed+ is Ruby that runs
# under it too, after the extension loaded.
RSpec.shared_examples 'loading under GC stress' do |ext, prints, want: ['true'], requires: %w[bundler/setup numo/narray], stressed: nil|
  it 'loads when the GC runs at every allocation' do
    so = File.expand_path("../../lib/mb/sound/#{ext}.so", __dir__)
    code = [*requires.map { |r| "require \"#{r}\"" }, 'GC.stress = true', 'require ARGV[0]', *stressed, 'GC.stress = false', "p #{prints}"].join('; ')
    out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`

    expect($?).to be_success, out
    # Last lines only: under `rake memcheck` (RUBY_FREE_AT_EXIT=1) Ruby
    # first warns "Free at exit is experimental".
    expect(out.lines.last(want.length).map(&:strip)).to eq(want), out
  end
end

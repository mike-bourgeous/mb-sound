# Sort ties in another order, to find code whose result depends on the
# order Ruby's sort leaves equal keys in.  Ruby's sort is not stable, and
# its tie order differs between platforms: natively on macOS, three notes
# of a chord sorted by their start came out in another order than on Linux
# (native-spec-fixes-1, 2026-12-10), so what a mono synth or a voice
# allocator played depended on the machine.
#
# Inside TieShuffle.with (or for a whole run with MB_SOUND_SHUFFLE_TIES=seed,
# a diagnostic), Enumerable#sort, #sort_by, Array#sort, #sort!, and
# #sort_by! shuffle their receiver (seeded) before sorting, so any tie
# order a platform could give shows up here as a different result.  Code
# that sorts by a key with ties sorts stably instead:
# `list.sort_by.with_index { |e, i| [e.start, i] }`.
#
# With MB_SOUND_SHUFFLE_TIES_SITES=1 too, the lib/ lines whose sorts came
# out in another order shuffled are printed at exit with their counts: the
# candidates (a tie order that changes nothing, as among equal numbers,
# never shows).
module TieShuffle
  # The Random for a whole run (MB_SOUND_SHUFFLE_TIES=seed), all threads.
  @run_rng = (Random.new(Integer(ENV['MB_SOUND_SHUFFLE_TIES'])) if ENV['MB_SOUND_SHUFFLE_TIES'].to_s.match?(/\A\d+\z/))

  # { "lib/...rb:line" => count } with MB_SOUND_SHUFFLE_TIES_SITES=1.
  SITES = (Hash.new(0) if ENV['MB_SOUND_SHUFFLE_TIES_SITES'] == '1')
  LIB = File.expand_path('../../lib/', __dir__)

  # The Random that shuffles in this thread now, or nil.
  def self.rng
    return nil if Thread.current[:tie_shuffle_paused]

    Thread.current[:tie_shuffle_rng] || @run_rng
  end

  # Runs the block with sort ties shuffled by a Random seeded with +seed+
  # (in this thread).
  def self.with(seed: 1)
    old = Thread.current[:tie_shuffle_rng]
    Thread.current[:tie_shuffle_rng] = Random.new(seed)
    yield
  ensure
    Thread.current[:tie_shuffle_rng] = old
  end

  # Runs the block without shuffling (the shuffle's own sorts).
  def self.paused
    old = Thread.current[:tie_shuffle_paused]
    Thread.current[:tie_shuffle_paused] = true
    yield
  ensure
    Thread.current[:tie_shuffle_paused] = old
  end

  # The block's sort of +list+ shuffled (paused), or nil when not
  # shuffling.
  def self.sorted(list)
    r = rng or return nil
    paused do
      out = yield list.to_a.shuffle(random: r)
      note_site(out) { yield list.to_a } if SITES
      out
    end
  end

  # Counts the first lib/ caller if the plain sort (the block) differs
  # from +out+.
  def self.note_site(out)
    site = caller_locations(2, 8).find { |l|
      path = l.absolute_path.to_s
      path.start_with?(LIB) && !path.end_with?('/tie_shuffle.rb')
    }
    return unless site
    return if yield == out

    SITES["lib#{site.absolute_path.delete_prefix(LIB)}:#{site.lineno}"] += 1
  end

  if SITES
    at_exit do
      next if SITES.empty?

      $stderr.puts "\nSorts whose tie order changed their result (MB_SOUND_SHUFFLE_TIES_SITES):"
      SITES.sort_by { |k, v| [-v, k] }.each { |k, v| $stderr.puts format('%6d  %s', v, k) }
    end
  end

  # Sorts +list+ by the block's keys, computed in +list+'s order (as Ruby's
  # sort_by does, so `sort_by.with_index` counts the receiver's order),
  # with the pairs shuffled before sorting; nil when not shuffling.
  def self.sorted_by(list, block)
    r = rng or return nil
    paused do
      keyed = []
      # (one value per element, packed as sort_by yields it: an enumerator
      # of pairs gives the pair)
      list.each { |*args| v = args.length == 1 ? args[0] : args; keyed << [block.call(v), v] }
      out = keyed.shuffle(random: r).sort_by(&:first).map!(&:last)
      note_site(out) { keyed.each_with_index.sort_by { |(k, _), i| [k, i] }.map! { |(_, e), _| e } } if SITES
      out
    end
  end

  module EnumerableSorts
    def sort_by(&block)
      return super unless block

      TieShuffle.sorted_by(self, block) || super
    end

    def sort(&block)
      TieShuffle.sorted(self) { |s| s.sort(&block) } || super
    end
  end

  module ArraySorts
    def sort(&block)
      TieShuffle.sorted(self) { |s| s.sort(&block) } || super
    end

    def sort!(&block)
      s = TieShuffle.sorted(self) { |l| l.sort!(&block) }
      s ? replace(s) : super
    end

    def sort_by!(&block)
      return super unless block

      s = TieShuffle.sorted_by(self, block)
      s ? replace(s) : super
    end
  end
end

Enumerable.prepend(TieShuffle::EnumerableSorts)
Array.prepend(TieShuffle::ArraySorts)

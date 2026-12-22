# Pairs of settings of SettingStates' examples (SettingPairs), for one part of
# a family (spec/lib/mb/sound/graph_node/setting_pairs/): every pair at its
# ends for a refusal, a stop, or a NaN, and a few drawn ones by their sound.
require_relative 'setting_pairs'

RSpec.shared_examples 'pairs of settings' do |family, part|
  describe("#{family}, part #{part + 1}", :aggregate_failures) do
    after { MB::Sound.rewind }

    SettingStates.part(family, part).each_with_index do |e, i|
      mine = ->(p) { p == e.key || p.start_with?("#{e.key}/", "#{e.key}.") }

      # (a third of the examples every day, all in the slow tier)
      it "#{e.holder} (#{e.key}), every pair at its ends", slow: i % 3 != 1, render_budget: { seconds: 900, reason: 'every pair of settings turned in one Session' } do
        [true, false].first(ENV['SLOW'] == '1' ? 2 : 1).each do |planned|
          turns, why = SettingPairs.sweep(SettingStates.code(e), Random.new(i), most: ENV['SLOW'] == '1' ? (planned ? 1500 : 400) : 60, planned: planned, prefix: mine)
          expect(why).to be_nil, "#{turns.inspect}#{', unplanned' unless planned}: #{why}"
        end
      end

      # (every day one pair of every third example; the slow tier 8 of each)
      it "#{e.holder} (#{e.key}), played, saved, and printed", slow: i % 3 != 0, render_budget: { seconds: 900, reason: 'pairs of settings, played, saved, and printed' } do
        code = SettingStates.code(e)
        _, c = SettingStates.play(code, [[1, nil]])
        cells = c.entries.filter_map { |p, x| [p.to_s, x.knob] if x.knob&.cell && mine.(p.to_s) }
        seed = Integer(ENV.fetch('PAIRS_SEED', 1))
        SettingPairs.draw(cells, ENV['SLOW'] == '1' ? 8 : 1, Random.new(seed * 1000 + i)).each do |turns|
          what = turns.map { |path, v| "#{path} #{v.inspect}" }.join(', then ')
          live = [true, false].map { |planned| SettingPairs.play(code, turns, planned: planned, live: true) }
          from_start = SettingPairs.play(code, turns, save: SettingPairs.unsaved(e).nil?)
          (live + [from_start]).each do |r|
            expect(r.alive).to be(true), "#{what}: the player stopped"
            expect(r.samples.isfinite.all?).to be(true), "#{what}: not finite"
            expect(r.said).to eq(''), "#{what}: #{r.said}"
          end
          a, b = live.map(&:samples)
          expect((a - b).abs.max).to be <= 2e-3 * [b.abs.max, 0.05].max, "#{what}: planned and unplanned differ by #{(a - b).abs.max}"
          next unless from_start.set

          x = from_start.samples
          near = 2e-3 * [x.abs.max, 0.05].max
          loaded, said = SettingPairs.again(set: from_start.set)
          expect(said.strip).to eq(''), "#{what}, saved: #{said}"
          expect((loaded - x).abs.max).to be <= near, "#{what}: the saved set is off by #{(loaded - x).abs.max} (peak #{x.abs.max})" unless SettingPairs.loads_otherwise(e, turns)
          printed, = SettingPairs.again(ruby: from_start.ruby)
          next if SettingPairs.apart(e, turns) || SettingPairs.loads_otherwise(e, turns)
          # (a turn the call can't hold is a line after it, an input range of
          # nothing: it glides from the call's number at the start)
          landed = from_start.ruby.match?(/^turn /) ? 4800 : 0
          expect((printed - x)[landed..].abs.max).to be <= near, "#{what}: the printed Ruby is off by #{(printed - x).abs.max} (peak #{x.abs.max}):\n#{from_start.ruby}"
        end
      end
    end
  end
end

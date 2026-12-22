# The states of SettingStates' examples as specs, for one part of a family
# (spec/lib/mb/sound/graph_node/setting_states/).  The everyday tier runs the
# first example of each part, seven in all (every one took 15 minutes on the
# Mac laptop); the slow tier runs them all.  After changing one class:
#     SLOW=1 bundle exec rspec spec/lib/mb/sound/graph_node/setting_states -e 'FourPole'
require_relative 'setting_states'

RSpec.shared_examples 'every setting in every state' do |family, part|
  describe("#{family}, part #{part + 1}", :aggregate_failures) do
    after { MB::Sound.rewind }

    SettingStates.part(family, part).each_with_index do |e, at|
      # (in a voice, plain; inside .oversample; planned and unplanned)
      [false, *(true unless e.fixed_rate)].each do |over|
        it "#{e.holder} (#{e.key})#{' inside .oversample' if over}", slow: over || at > 0, render_budget: { seconds: 900, reason: 'every setting through every state, three times' } do
          code = SettingStates.code(e, oversample: over)
          # (twice round: a voice that slept wakes as one given numbers does)
          (ref,), = SettingStates.play(code, [[SettingStates::LOOP * 2, nil]], cells: false)
          (still,), c = SettingStates.play(code, [[SettingStates::LOOP * 2, nil]])
          expect((ref - still).abs.max).to eq(0), "#{e.key}: a cell at rest isn't the number in the code"
          cells = c.entries.filter_map { |p, x| [p.to_s, x.knob] if x.knob&.cell && (p.to_s == e.key || p.to_s.start_with?("#{e.key}/", "#{e.key}.")) }
          expect(cells).not_to be_empty, "#{e.key} has no cell here: #{c.entries.keys}"

          # (the everyday tier turns three of them, spread over the list; the
          # slow tier each one)
          cells = [0, cells.length / 2, -1].map { |i| cells[i] }.uniq unless ENV['SLOW'] == '1'
          cells.each do |path, k|
            from = k.cell.written
            to = k.spec.choices? ? (from == 0 ? 1.0 : 0.0) : k.spec.value(0.6)
            to = k.spec.value(0.3) if to == from
            steps = SettingStates.history(code, path, from, to, choices: k.spec.choices?)
            runs = [true, false].map { |planned| SettingStates.play(code, steps.values, planned: planned) }
            runs.each_with_index do |(parts, _, alive), i|
              how = "#{path} #{i == 0 ? 'planned' : 'unplanned'}"
              expect(alive).to be(true), "#{how}: the player stopped"
              steps.keys.zip(parts) { |step, x| expect(x.isfinite.all?).to be(true), "#{how}, #{step}: not finite" }
            end
            parts = steps.keys.zip(runs[0][0]).to_h
            steps.keys.each_with_index do |step, i|
              # (an open bug, knobs or not: inside .oversample, the first note a
              # re-run builds differs planned and unplanned for a block)
              next if over && %i[asleep woken].include?(step)
              a, b = runs.map { |r| r[0][i] }
              expect((a - b).abs.max).to be <= 2e-3 * [b.abs.max, 0.05].max, "#{path}, #{step}: planned and unplanned differ by #{(a - b).abs.max}"
            end
            next if e.silent.key?(path)
            # (against the same steps with nothing turned: the same notes, so a
            # difference is the turn's)
            still = steps.transform_values { |blocks, _| [blocks, nil] }
            still[:rebuilt][1] = ->(_) { MB::Sound.track(:x, SettingStates::RIFF.call, &code) }
            ref = steps.keys.zip(SettingStates.play(code, still.values)[0]).to_h
            changed = %i[turned cable woken].select { |step| parts[step] }.to_h { |step| [step, (parts[step] - ref[step]).abs.max > 1e-4] }
            # (a resampler reads ahead: a turn as a note starts there may wait
            # for the next)
            changed.delete(:turned) if over
            expect(changed.reject { |_, v| v }.keys).to eq([]), "#{path}: from #{from} to #{to} changes nothing (say why in the example's silent:)"
            next if e.leaves.key?(path)
            expect((parts[:asleep] - ref[:asleep]).abs.max).to be < 1e-3, "#{path}: back at the code's #{from} after a re-run, it sounds otherwise"
          end
        end
      end
    end
  end
end

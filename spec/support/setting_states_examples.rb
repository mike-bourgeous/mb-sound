# The states of SettingStates' examples as specs, for one part of a family
# (spec/lib/mb/sound/graph_node/setting_states/).  A suite runs a sample of
# them (SweepSample).  After changing one class:
#     SWEEP=all bundle exec rspec spec/lib/mb/sound/graph_node/setting_states -e 'FourPole'
require_relative 'setting_states'

RSpec.shared_examples 'every setting in every state' do |family, part|
  describe("#{family}, part #{part + 1}", :aggregate_failures) do
    after { MB::Sound.rewind }

    # (in a voice, plain; inside .oversample; planned and unplanned)
    list = SettingStates.part(family, part)
    # (a sample: one of each part plain, and in the slow tier one of all inside
    # .oversample, which takes four times as long)
    parts = SettingStates::PARTS.flat_map { |f, n| Array.new(n) { |i| [f, i] } }
    here = SweepSample.places(parts.length, 1) == [parts.index([family, part])]
    { false => [list, 1, 1], true => [list.reject(&:fixed_rate), 0, here ? 1 : 0] }.each do |over, (rows, daily, full)|
      SweepSample.rows(rows, daily: daily, full: full, salt: over ? 1 : 0) do |e, at, tier|
        it "#{e.holder} (#{e.key})#{' inside .oversample' if over}", **tier, render_budget: { seconds: 900, reason: 'every setting through every state, three times' } do
          code = SettingStates.code(e, oversample: over)
          # (twice round: a voice that slept wakes as one given numbers does)
          (ref,), = SettingStates.play(code, [[SettingStates::LOOP * 2, nil]], cells: false)
          (still,), c = SettingStates.play(code, [[SettingStates::LOOP * 2, nil]])
          expect((ref - still).abs.max).to eq(0), "#{e.key}: a cell at rest isn't the number in the code"
          cells = c.entries.filter_map { |p, x| [p.to_s, x.knob] if x.knob&.cell && (p.to_s == e.key || p.to_s.start_with?("#{e.key}/", "#{e.key}.")) }
          expect(cells).not_to be_empty, "#{e.key} has no cell here: #{c.entries.keys}"

          # (three of them, or one inside .oversample; the whole sweep each one)
          cells = SweepSample.take(cells, over ? 1 : 3, at)
          cells.each do |path, k|
            from = k.cell.written
            to = k.spec.choices? ? (from == 0 ? 1.0 : 0.0) : k.spec.value(0.6)
            to = k.spec.value(0.3) if to == from
            steps = SettingStates.history(code, path, from, to, choices: k.spec.choices?)
            # (at rest nothing in its path changes: before the first turn, once a
            # cable is off again, and in what the line typed again built)
            seen = []
            looks = steps.map { |step, (blocks, act)|
              look = { turned: :before, rebuilt: :unwired, woken: :again }[step]
              [blocks, look ? ->(s) { seen << [look, SettingStates.path_at_rest(s, path)]; act.call(s) } : act]
            }
            runs = [true, false].map { |planned| SettingStates.play(code, looks, planned: planned) }
            seen.each_slice(3).zip(%w[planned unplanned]) do |(before, *after), how|
              after.each { |look, now| expect(now).to eq(before[1]), "#{path}, #{how}, #{look}: at rest its path is #{now}, not #{before[1]}" }
            end
            runs.each_with_index do |(parts, _, alive), i|
              how = "#{path} #{i == 0 ? 'planned' : 'unplanned'}"
              expect(alive).to be(true), "#{how}: the player stopped"
              steps.keys.zip(parts) { |step, x| expect(x.isfinite.all?).to be(true), "#{how}, #{step}: not finite" }
            end
            unless over || k.spec.choices?
              was = now = nil
              wire = -> { was, now = SettingStates.note_cable_paths(code, path) }
              SettingStates.note_cable_warns?(e, path) ? (expect(&wire).to output(/an unseen reader/).to_stderr) : wire.call
              if (why = SettingStates.note_cable_leaves(e, path))
                expect(was.nil? || now != was).to be(true), "#{path}: a notes' cable leaves nothing now; take it out of NOTE_CABLE_LEAVES (#{why})"
              else
                expect(now).to eq(was), "#{path}: once a cable of the notes' is off its path is #{now}, not #{was}"
              end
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

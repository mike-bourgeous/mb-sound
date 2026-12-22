# Every setting of SettingStates' examples at its ends, a number in the code
# against its knob (SettingEnds), for one part of a family
# (spec/lib/mb/sound/graph_node/setting_ends/).
require_relative 'setting_ends'

RSpec.shared_examples 'every setting at its ends' do |family, part|
  describe("#{family}, part #{part + 1}", :aggregate_failures) do
    after { MB::Sound.rewind }

    # (a sample: SweepSample)
    list = SettingStates.part(family, part)
    SweepSample.rows(list, daily: (list.length / 4.0).ceil, full: (list.length / 2.0).ceil) do |e, i, tier|
      it "#{e.holder} (#{e.key})", **tier, render_budget: { seconds: 900, reason: 'every setting at each of its ends, as a number and as a knob' } do
        _, c = SettingStates.play(SettingStates.code(e), [[1, nil]])
        cells = c.entries.filter_map { |p, x| [p.to_s, x.knob] if x.knob&.cell && (p.to_s == e.key || p.to_s.start_with?("#{e.key}/", "#{e.key}.")) }
        expect(cells).not_to be_empty
        ends = cells.flat_map { |path, k| SettingEnds.values(k).map { |v| [path, k, v] } }
        unless SweepSample::WHOLE
          # (one setting an example at 0, where it means something, and in the
          # slow tier two ends of any; the whole sweep each at every end, and
          # each choice of an option)
          zero = ends.select { |_, k, v| v == 0.0 && k.cell.written != 0 && k.spec.range.cover?(0.0) }
          ends = SweepSample.take(zero.empty? ? ends : zero, 1, i) | (SPEC_SLOW ? SweepSample.take(ends, 2, i) : [])
        end
        ends.each do |path, k, to|
          [true, *(false if (SPEC_SLOW || SweepSample::WHOLE) && to == 0.0)].each do |planned|
            r = SettingEnds.compare(e, path, k, to, planned: planned)
            what = "#{path} #{to.inspect}#{' unplanned' unless planned}"
            expect(r.kind).not_to eq(:track_refused), "#{what}: a track refuses what the code takes elsewhere: #{r.why}"
            if r.kind == :refused && to && !k.spec.choices? && k.spec.range.cover?(to)
              expect(SettingEnds.noted(SettingEnds::REFUSED, path, to)).not_to be_nil, "#{what}: a knob goes there and the code refuses it: #{r.why}"
            end
            # (nil is refused as it is given, not as it plays)
            expect(r.kind).not_to eq(:stopped), "#{what}: it builds, then stops the player"
            next unless r.kind == :played

            expect(r.rest).to eq(0), "#{what}: a knob at rest there isn't the number in the code (off by #{r.rest}, peak #{r.level})"
            next if r.turned.nil?
            why, db = SettingEnds.noted(SettingEnds::APART, path, to)
            expect(r.db.abs).to be <= (db || 0.1), "#{what}: a knob turned there is #{r.db.round(2)} dB from the number"
            expect(r.turned).to be <= 2e-3 * [r.level, 0.05].max, "#{what}: a knob turned there is off the number by #{r.turned} (peak #{r.level})" unless why
          end
        end
      end
    end
  end
end

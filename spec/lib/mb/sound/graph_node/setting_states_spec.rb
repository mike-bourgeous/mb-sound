require_relative '../../../../support/setting_states'

SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4') { |v| v.hz.saw.lp4(800, resonance: 0.4) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'wavetable') { |v| v.hz.wavetable(:basic, scan: 0.3) }
SettingStates.example('MB::Sound::GraphNode::MapNode', 'lp4') { |v| v.hz.saw.lp4(v.env(0.01, 0.1, 0.3, 0.1).around(700, 2.oct)) }
SettingStates.example('MB::Sound::GraphNode::Strip', 'mix') { |v| v.hz.saw * 0.4 + v.hz.square * 0.3 }
SettingStates.example('MB::Sound::GraphNode::FilterBank', 'filter_bank') { |v| v.hz.saw.filter_bank([300, 800], width: 2.0, gain: [1, 0.5]) }
SettingStates.example('MB::Sound::Notes::NoteEnvelope', 'env') { |v| v.hz.saw * v.env(0.01, 0.04, 0.5, 0.05) }
SettingStates.example('MB::Sound::Envelope', 'env', silent: %w[time level curve shape].to_h { |n| ["env/segment[2]/#{n}", 'the release, never reached: it holds for a minute'] }) { |v| v.hz.saw * MB::Sound.env([[1, 0.02], [0.2, 0.06], [0, 0.1]], release_at: 2, loop: true, hold: 60) }
SettingStates.example('MB::Sound::Notes::Glide', 'glide') { |v| v.hz.glide(0.05).saw }
SettingStates.without('MB::Sound::GraphNode::Formant', 'formant', 'its bands are the vowels') { |v| v.hz.saw.formant(:a) }
SettingStates.example('MB::Sound::Tone', 'wavetable') { |v| 110.hz.wavetable(:basic, scan: 0.3) }
SettingStates.example('MB::Sound::GraphNode::Flanger', 'flanger', after: true, leaves: { 'flanger/rate' => 'the LFO goes on from where the turn left it' }) { |x| x.flanger(:jet, mix: 0.6, depth: 0.7) }

RSpec.describe('every declared setting, in every state a live number has', :aggregate_failures) do
  examples = SettingStates::EXAMPLES

  after { MB::Sound.rewind }

  # The classes a graph can hold whose settings are cells: those that declare,
  # and those that inherit declarations.
  def self.holders
    MB::Sound::GraphNode::Declared.classes.select { |c| c.is_a?(Class) && c != MB::Sound::GraphNode::BuilderSection::Setting }
      .flat_map { |c| [c, *ObjectSpace.each_object(c.singleton_class).to_a] }.uniq
      .select { |c| c.name&.start_with?('MB::Sound') && !(c.declared.empty? && c.declared_families.empty?) }.map(&:name).sort
  end

  it 'has an example of every class with declared settings, inherited ones too' do
    expect(holders = self.class.holders).to include('MB::Sound::GraphNode::FourPole', 'MB::Sound::Notes::NoteEnvelope')
    left = holders - examples.map(&:holder) - SettingStates::WITHOUT.keys
    expect(left).to eq([]), "#{left.inspect}: give each a SettingStates.example (a subclass inherits its parent's settings: check that each means the same there)"
  end

  SettingStates::WITHOUT.each do |holder, (e, why)|
    it "#{holder} has none: #{why}" do
      _, c = SettingStates.play(SettingStates.code(e), [[2, nil]])
      expect(c.entries.keys.grep(%r{\A#{e.key}/})).to eq([])
    end
  end

  examples.each do |e|
    # (in a voice, plain; inside .oversample; planned and unplanned)
    [false, true].each do |over|
      it "#{e.holder} (#{e.key})#{' inside .oversample' if over}", slow: over, render_budget: { seconds: 900, reason: 'every setting through every state, three times' } do
        code = SettingStates.code(e, oversample: over)
        (ref,), = SettingStates.play(code, [[SettingStates::LOOP, nil]], cells: false)
        (still,), c = SettingStates.play(code, [[SettingStates::LOOP, nil]])
        expect((ref - still).abs.max).to eq(0), "#{e.key}: a cell at rest isn't the number in the code"
        cells = c.entries.filter_map { |p, x| [p.to_s, x.knob] if x.knob&.cell && (p.to_s == e.key || p.to_s.start_with?("#{e.key}/", "#{e.key}.")) }
        expect(cells).not_to be_empty, "#{e.key} has no cell here: #{c.entries.keys}"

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

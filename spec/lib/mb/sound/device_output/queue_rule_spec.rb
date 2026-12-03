RSpec.describe(MB::Sound::DeviceOutput::QueueRule, :aggregate_failures) do
  # Rules on a virtual clock: each step gives the time, new dropouts, and
  # the writer's load, as DeviceOutput#write would; the rule answers with a
  # queue limit to set (applied here as the playback would, clamped to
  # +max+).
  let(:said) { [] }
  let(:say) { ->(text, severity) { said << [severity, text] } }

  def run(rule, limit, steps)
    steps.each do |t, dropouts, load|
      to = rule.step(now: t, dropouts: dropouts, active: true, limit: limit, load: load)
      limit = [to, rule.max].min if to
    end
    limit
  end

  describe MB::Sound::DeviceOutput::QueueRule::Hold do
    # :low at 48 kHz: 512 frames (10.7 ms), up to the :safe queue
    let(:rule) { described_class.new(base: 512, max: 4080, rate: 48000, profile: :low, say: say, now: 0.0) }

    it 'keeps the queue through one dropout and says so in one dim line' do
      expect(run(rule, 512, [[1.0, 1, 0.3], [1.01, 0, 0.3], [1.2, 1, 0.3], [5.0, 0, 0.3]])).to eq(512)
      expect(said.length).to eq(1)
      expect(said[0][0]).to eq(:note)
      expect(said[0][1]).to start_with('Audio dropout on :low: the output queue stays at 11 ms')
      expect(rule.mode).to eq(:steady)
    end

    it 'keeps the queue through occasional dropouts (the maintainer\'s 2026-12-02 pattern, 10-40 s apart)' do
      steps = [5, 25, 47, 60, 101, 140].map { |t| [t.to_f, 1, 0.4] }
      expect(run(rule, 512, steps)).to eq(512)
      expect(said.map(&:first).uniq).to eq([:note])
      # (one text: the messages pane counts it instead of listing it again)
      expect(said.map(&:last).uniq.length).to eq(1)
    end

    it 'raises the queue one bounded step on a burst over the threshold, saying so once' do
      limit = run(rule, 512, [[1.0, 1, 0.9], [3.0, 1, 0.9], [4.5, 1, 0.9]])
      expect(limit).to eq(768)
      expect(rule.mode).to eq(:raised)
      warns = said.select { |s, _| s == :warn }.map(&:last)
      expect(warns).to eq([
        'Audio dropouts on :low are frequent (3 in 10 s): raising the output queue above 11 ms, at most to 21 ms; ' \
        'back at 11 ms after 10 s without dropouts (or at `latency :low`)'
      ])
    end

    it 'holds the ceiling and says once that it cannot hold the profile' do
      steps = (0...20).map { |i| [1.0 + i * 0.4, 1, 0.95] }
      limit = run(rule, 512, steps)
      expect(limit).to eq(1024) # twice :low's queue
      expect(rule.mode).to eq(:capped)
      warns = said.select { |s, _| s == :warn }.map(&:last)
      expect(warns.length).to eq(2)
      expect(warns[1]).to eq('Cannot hold :low: 3 dropouts in 10 s even at 21 ms (load 95 %); the queue stays at 21 ms: ' \
        'stop a part, use lighter patches, or `latency :default` (a 50 ms queue)')

      # More dropouts: no more queue, no more lines
      said.clear
      expect(run(rule, limit, (0...30).map { |i| [10.0 + i * 0.2, 2, 0.95] })).to eq(1024)
      expect(said).to eq([])
    end

    it 'comes back to the profile\'s queue after its recover time without dropouts' do
      limit = run(rule, 512, (0...10).map { |i| [1.0 + i * 0.3, 1, 0.9] })
      expect(limit).to eq(1024)
      said.clear
      last = 1.0 + 9 * 0.3

      expect(run(rule, limit, [[last + 9.9, 0, 0.5]])).to eq(1024)
      limit = run(rule, limit, [[last + 10.0, 0, 0.5]])
      expect(limit).to eq(512)
      expect(rule.mode).to eq(:steady)
      expect(said).to eq([[:note, "No audio dropouts for 10 s: the output queue is back at :low's 11 ms"]])

      # and a later single dropout keeps it again
      expect(run(rule, limit, [[last + 30, 1, 0.5]])).to eq(512)
    end

    it 'goes to the ceiling at once when the render cannot keep up, naming the load' do
      steps = (0..25).map { |i| [i * 0.1, 0, 1.3] }
      limit = run(rule, 512, steps)
      expect(limit).to eq(1024)
      expect(rule.mode).to eq(:capped)
      expect(said.length).to eq(1)
      expect(said[0][1]).to start_with('Cannot hold :low: the render takes 130 % of real time (for 2 s), so no queue keeps up')

      # no recovery while overloaded, even without dropouts
      expect(run(rule, limit, (0..200).map { |i| [3.0 + i * 0.1, 0, 1.2] })).to eq(1024)
      expect(said.length).to eq(1)
      # recovery once the load drops and nothing drops out
      expect(run(rule, limit, [[24.0, 0, 0.6], [35.0, 0, 0.6]])).to eq(512)
    end

    it 'has a transition for every state and event' do
      states = described_class::TRANSITIONS.keys
      events = %i[frequent full overload quiet]
      states.each do |st|
        expect(described_class::TRANSITIONS[st].keys).to match_array(events)
        expect(states).to include(*described_class::TRANSITIONS[st].values)
      end
    end

    # A random walk of dropouts and loads (seeded): the queue stays between
    # the profile's size and the ceiling, each "frequent" or "Cannot hold"
    # line comes once per episode, and quiet always brings it back.
    it 'stays between its size and the ceiling on random walks, and always comes back' do
      5.times do |seed|
        rng = Random.new(seed)
        said.clear
        r = described_class.new(base: 512, max: 4080, rate: 48000, profile: :low, say: say, now: 0.0)
        limit = 512
        t = 0.0
        2000.times do
          t += rng.rand(0.001..0.4)
          drops = rng.rand < 0.15 ? rng.rand(1..3) : 0
          load = rng.rand < 0.1 ? rng.rand(0.9..1.6) : rng.rand(0.2..0.9)
          to = r.step(now: t, dropouts: drops, active: true, limit: limit, load: load)
          limit = to if to
          expect(limit).to be_between(512, 1024), "seed #{seed} at #{t}"
          expect(described_class::TRANSITIONS.keys).to include(r.mode)
          expect(r.mode == :steady).to eq(limit == 512) if r.mode != :steady || to
        end
        # (a frequent line only after the queue came back to its size)
        frequent = said.each_index.select { |i| said[i][1].include?('are frequent') }
        backs = said.each_index.select { |i| said[i][1].include?('is back at') }
        frequent.each_cons(2) { |a, b| expect(backs.any? { |x| x > a && x < b }).to eq(true), "seed #{seed}" }

        limit = r.step(now: t + 10.5, dropouts: 0, active: true, limit: limit, load: 0.5) || limit
        expect(limit).to eq(512)
        expect(r.mode).to eq(:steady)
      end
    end

    it 'takes its settings from the profile and refuses unknown ones' do
      r = described_class.new(base: 512, max: 4080, rate: 48000, profile: :low, say: say, settings: { dropouts: 5, ceiling: 3 })
      expect(r.settings[:dropouts]).to eq(5)
      expect(r.ceiling).to eq(1536)
      expect { described_class.new(base: 512, max: 4080, rate: 48000, profile: :low, say: say, settings: { drops: 2 }) }.to raise_error(ArgumentError, /drops/)
    end

    it 'follows a new size (the server period changed), the ceiling with it' do
      r = described_class.new(base: 2048, max: 4080, rate: 48000, profile: :low, say: say)
      expect(r.ceiling).to eq(4080) # (twice 2048 is past the :safe queue)
      expect(r.rebase(512, 2048)).to eq(512)
      expect(r.ceiling).to eq(1024)
    end
  end

  describe MB::Sound::DeviceOutput::QueueRule::Grow do
    let(:rule) { described_class.new(base: 2400, max: 4080, rate: 48000, profile: :default, say: say, now: 0.0) }

    it 'grows by half per dropout up to the cap, saying it once per change of direction' do
      limit = run(rule, 2400, [[1.0, 1], [1.5, 1], [2.0, 1], [2.5, 1]])
      expect(limit).to eq(4080)
      expect(said).to eq([[:warn, "Audio dropouts: raising the output queue above :default's 50 ms, at most to 85 ms (the status row shows it; `latency` and `dropouts` explain)"]])

      said.clear
      limit = run(rule, limit, [[12.5, 0], [12.6, 0], [22.6, 0]])
      expect(limit).to eq(2400)
      expect(said).to eq([[:note, "No audio dropouts for 10 s: lowering the output queue back toward :default's 50 ms"]])

      # a dropout right after lowering doubles the wait, as before
      run(rule, limit, [[23.0, 1]])
      expect(rule.shrink_wait).to eq(20.0)
      expect(said.last.first).to eq(:warn)
    end
  end
end

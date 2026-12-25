require_relative '../../../../support/setting_states'

# Every live cable fades over 5 ms as it lands, is muted or unmuted, or is taken
# out (GraphNode::Knob::Gate), whichever way it works (spec/support/cable_ways.rb).
RSpec.describe(MB::Sound::GraphNode::Knob::Gate, :aggregate_failures) do
  describe 'the fades of live cables' do
    before { @sessions = [] }

    after do
      @sessions.each(&:close)
      MB::Sound.rewind
    end

    def session(size)
      MB::Sound.rewind
      MB::Sound.seed(1)
      MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true).tap { |s| @sessions << s }
    end

    def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

    def play(s, frames)
      out = []
      while frames > 0
        n = [s.buffer_size, frames].min
        out << s.process_buffer(n)[0].dup
        frames -= n
      end
      Numo::SFloat.zeros(0).concatenate(*out)
    end

    # (constant sounds: what is heard is the knob :"<name>/around/base")
    GATED_PAD = ->(_) { 1.constant * 1.constant.around(0.5, 0) }
    GATED_LEAD = ->(c) { c.synth(voices: 1) { |v| 1.constant.around(0.5, 0) * v.amp_env(0.001, 0.01, 1, 0.1) } }

    { 'for every reader' => [GATED_PAD, -> { 1.constant * 1 }], 'per note' => [GATED_LEAD, -> { :velocity }] }.each do |kind, (sound, source)|
      it "glides straight over 5 ms at any block size: a cable #{kind}" do
        out = [64, 128, 800].map { |size|
          s = session(size)
          run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &sound); bg :x }
          all = play(s, 9600)
          path = nil
          [-> { path = wire(:"x/around/base", source.call, 0.3) }, -> { mute path }, -> { unmute path }, -> { unwire path }, -> { undo }].each_with_index do |line, i|
            was = all[-1]
            run(s, &line)
            part = play(s, 4800)
            steps = (part - Numo::SFloat[was].concatenate(part[0..-2])).abs
            total = (part[-1] - was).abs
            expect(total).to be > 0.1
            expect(steps.max).to be_within(1e-4).of(total / 240), "line #{i} at #{size}"
            expect(part[239..].minmax.sum / 2).to be_within(1e-6).of(part[-1])
            all = all.concatenate(part)
          end
          all
        }
        expect(out[1]).to eq(out[0])
        expect(out[2]).to eq(out[0])
      end
    end

    # (a name before a slash is a track's, or a rack's, a bus's, or nobody's)
    {
      "a set's knob" => [:m, ->(_) { knob(:m, 0.5, range: 0..2) }],
      "a set's knob with a slash" => [:"my/m", ->(_) { knob(:"my/m", 0.5, range: 0..2) }],
      "a rack's knob" => [:"dub/m", ->(_) { arack(:dub) { |x| x * knob(:m, 0.5, range: 0..2) } }],
      "a bus's effect" => [:"b/around/base", ->(_) { bus(:b) { |b| b * 1.constant.around(0.5, 0) } }, ->(_) { feed :x, :b, 0.db }],
      'a send' => [:"x>b", ->(_) { bus(:b) { |b| b * 1 } }, ->(_) { feed :x, :b, 0.5 }],
      "a track's level" => [:"x/level", nil, ->(_) { level :x, 0.5 }],
      "the master's effect" => [:"master/around/base", ->(_) { master { |m| m * 1.constant.around(0.5, 0) } }],
    }.each do |name, (path, before, after)|
      it "fades on #{name}" do
        s = session(64)
        node = run(s) { before && instance_exec(nil, &before) }
        run(s) {
          track(:x, seq(MB::Sound::C3).n1.loop) { |_|
            case name
            when /slash|set's/ then 1.constant * knob(path)
            when /a rack/ then node.(1.constant * 1)
            else 1.constant * 1
            end
          }
          bg :x
        }
        run(s) { instance_exec(nil, &after) } if after
        was = play(s, 24_000)[-1]
        cable = nil
        [-> { cable = wire(path, 1.constant * 1, 0.3) }, -> { unwire cable }].each do |line|
          run(s, &line)
          part = play(s, 4800)
          expect((part[-1] - was).abs).to be > 0.05
          expect((part - Numo::SFloat[was].concatenate(part[0..-2])).abs.max).to be < (part[-1] - was).abs / 100
          was = part[-1]
        end
      end
    end

    it 'has done all it does by the time a stopped track resumes' do
      { land: [nil, 0.8], mute: [:mute, 0.5], unwire: [:unwire, 0.5] }.each do |what, (word, level)|
        [[GATED_PAD, -> { 1.constant * 1 }], [GATED_LEAD, -> { :velocity }]].each do |sound, source|
          base, out = [false, true].map { |wired|
            s = session(128)
            run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &sound); bg :x }
            play(s, 9600)
            path = nil
            wire = -> { run(s) { path = wire(:"x/around/base", source.call, 0.3) } if wired }
            wire.() if word
            play(s, 4800)
            run(s) { stop :x }
            play(s, 48_000)
            word ? (run(s) { send(word, path) } if wired) : wire.()
            play(s, 48_000)
            run(s) { resume :x }
            all = play(s, 24_000)
            all[all.gt(1e-4).where[0]..][0...2400]
          }
          ratio = out / base
          expect(ratio.max - ratio.min).to be < 1e-4, "#{what}, #{source.call.inspect}"
          expect(ratio[0]).to(level == 0.5 ? be_within(1e-4).of(1) : be > 1.1)
        end
      end
    end

    # (the settings' sweep holds the same for every setting: spec/support/setting_states_examples.rb)
    it 'leaves the path as it was once a cable is off: no node, no cable, and the same samples' do
      { reader: [GATED_PAD, -> { 1.constant * 1 }], note: [GATED_LEAD, -> { :velocity }] }.each do |kind, (sound, source)|
        paths = []
        out = [true, false].map { |wired|
          s = session(128)
          run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &sound); bg :x }
          play(s, 9600)
          paths << SettingStates.path_at_rest(s, 'around/base')
          path = nil
          [-> { path = wire(:"x/around/base", source.call, 0.3) }, -> { mute path }, -> { unmute path }, -> { unwire path }].each { |line|
            run(s, &line) if wired
            play(s, 4800)
          }
          # (0.1 s in the voices: Knob::Leaving)
          play(s, 9600)
          paths << SettingStates.path_at_rest(s, 'around/base')
          play(s, 48_000)
        }
        expect(paths.uniq.length).to eq(1), "#{kind}: #{paths.uniq}"
        expect(out[0]).to eq(out[1]), kind.to_s
      end
    end

    # (a tone's frequency kept the first cable for good and refused the next, and
    # a filter bank's band never got one)
    it 'comes and goes as often as it is typed on a tone\'s frequency and a filter bank\'s band' do
      {
        'saw/frequency' => [->(v) { 110.hz.saw * v.amp_env(0.001, 0.01, 1, 0.1) }, 0.2],
        'filter_bank/band[0]/frequency' => [->(v) { v.hz.saw.filter_bank([400, 1200], width: 0.3) * v.amp_env(0.001, 0.01, 1, 0.1) }, 1.oct],
      }.each do |setting, (voice, amount)|
        moved = [true, false].map { |wired|
          s = session(128)
          run(s) { track(:x, seq(MB::Sound::C3).n1.loop) { |c| c.synth(voices: 1) { |v| voice.(v) } }; bg :x }
          play(s, 9600)
          before = SettingStates.path_at_rest(s, setting)
          out = Array.new(3) {
            path = run(s) { wire(:"x/#{setting}", :velocity, amount) } if wired
            heard = play(s, 9600)
            run(s) { unwire(path) } if wired
            play(s, 24_000)
            heard
          }
          expect(SettingStates.path_at_rest(s, setting)).to eq(before), setting
          out
        }
        expect(moved[0].zip(moved[1]).map { |a, b| (a - b).abs.max }).to all(be > 0.01), setting
      end
    end

    it 'leaves nothing at work in the voices an older line built' do
      s = session(128)
      line = ->(note) { run(s) { track(:x, seq(note).n1.loop, &GATED_LEAD) } }
      line.(MB::Sound::C3)
      run(s) { bg :x }
      play(s, 9600)
      path = run(s) { wire(:"x/around/base", :velocity, 0.3) }
      play(s, 4800)
      expect { line.(MB::Sound::E3) }.to output(/kept your edit/).to_stdout
      play(s, 200_000)
      run(s) { unwire path }
      play(s, 48_000)
      k = s.knobs[:"x/around/base"]
      expect([k.moving_cables, k.resting?]).to eq([[], true])
    end

    it 'leaves for good where COMPARE ends as it is taken out' do
      { reader: [GATED_PAD, -> { 1.constant * 1 }], note: [GATED_LEAD, -> { :velocity }] }.each_value do |sound, source|
        [0, 64].each do |between|
          s = session(64)
          run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &sound); bg :x }
          dry = play(s, 9600)[-1]
          path = run(s) { wire(:"x/around/base", source.call, 0.3) }
          play(s, 4800)
          expect { run(s) { compare :x } }.to output(/.*/m).to_stdout if between == 0
          play(s, 4800) if between == 0
          run(s) { unwire path }
          play(s, between) if between > 0
          expect { run(s) { compare :x } }.to output(/.*/m).to_stdout
          play(s, 9600)
          expect { run(s) { compare :x } }.to output(/.*/m).to_stdout
          expect(play(s, 9600)[-1]).to eq(dry)
          expect(s.knobs[:"x/around/base"].moving_cables).to eq([])
        end
      end
    end

    it 'glides as an undo brings one back that was taken out while its track was stopped, and in blocks longer than its limit' do
      s = session(8192)
      run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &GATED_LEAD); bg :x }
      play(s, 8192)
      path = nil
      moves = [-> { path = wire(:"x/around/base", :velocity, 0.3) }, -> { mute path }, -> { unmute path }]
      out = moves.map { |line|
        run(s, &line)
        play(s, 8192)
      }
      out.each { |b| expect((b[1..] - b[0..-2]).abs.max).to be < 0.002 }

      s = session(128)
      run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &GATED_LEAD); bg :x }
      play(s, 9600)
      path = run(s) { wire(:"x/around/base", :velocity, 0.3) }
      play(s, 4800)
      k = s.knobs[:"x/around/base"]
      run(s) { stop :x }
      play(s, 48_000)
      state = k.cable_state(path.to_s.split('/').last)
      k.remove_cable(state[0].name)
      play(s, 48_000)
      run(s) { resume :x }
      400.times { break if play(s, 128)[-1] < 1e-4 } # (the rest of a note, then the next)
      1000.times { break if play(s, 128)[-1] > 0.1 }
      was = play(s, 9600)
      k.restore_cable(state[0].name, state)
      back = play(s, 4800)
      expect((back - Numo::SFloat[was[-1]].concatenate(back[0..-2])).abs.max).to be < 0.002
      expect(back[-1]).to be > was[-1] * 1.1
    end

    it 'has no step where lines come faster than it fades, and leaves nothing behind' do
      s = session(64)
      run(s) { track(:x, seq(MB::Sound::C3).n1.loop, &GATED_PAD); bg :x }
      out = [play(s, 4800)]
      path = nil
      [-> { path = wire(:"x/around/base", 1.constant * 1, 0.3) }, -> { undo }, -> { redo! }, -> { mute path }, -> { unwire path }, -> { undo }, -> { unmute path }, -> { unwire path }].each { |line|
        run(s, &line)
        out << play(s, 64)
      }
      out << play(s, 9600)
      all = out[0].concatenate(*out[1..])
      expect((all[1..] - all[0..-2]).abs.max).to be < 0.3 / 240 + 1e-4
      expect(all[-1]).to eq(0.5)
      k = s.knobs[:"x/around/base"]
      expect(k.moving_cables).to eq([])
      expect(k.resting?).to eq(true)
    end

    { 'of a track in an empty session' => [false, nil], 'of a track beside others' => [true, nil], 'of a track that waits for its bar' => [true, 2] }.each do |name, (others, bar)|
      it "is there from the first sample #{name}" do
        [[GATED_PAD, -> { 1.constant * 1 }], [->(c) { GATED_LEAD.(c) }, -> { :velocity }]].each do |sound, source|
          first = [true, false].map { |wired|
            s = session(256)
            run(s) { track(:other, seq(MB::Sound::C3).n1.loop) { |_| 0.constant * 1 }; bg :other } if others
            play(s, 9600) if others
            run(s) {
              track(:x, seq(MB::Sound::C3).n1.loop, &sound)
              wire :"x/around/base", source.call, 0.3 if wired
              bar ? at_bar(bar) { bg :x } : bg(:x)
            }
            all = play(s, 120_000)
            all[all.gt(1e-4).where[0]..][0...2400]
          }
          ratio = first[0] / first[1]
          expect(ratio.max - ratio.min).to be < 1e-4
          expect(ratio[0]).to be > 1.1
        end
      end
    end
  end

  it 'turns back from where it is, and at once where nobody hears it' do
    gate = described_class.new
    expect([gate.shut?, gate.glide(4, 48_000)]).to eq([true, nil])
    gate.turn(true)
    expect(gate.glide(120, 48_000)[-1]).to be_within(1e-6).of(0.5)
    gate.turn(false)
    expect(gate.shut?).to eq(false)
    back = gate.glide(500, 48_000)
    expect([back[0], back[239], back[-1]]).to match([be_within(1e-6).of(0.5 - 0.5 / 240), 0, 0])
    expect([gate.shut?, gate.moving?]).to eq([true, false])
    gate.turn(true, glide: false)
    expect([gate.level, gate.moving?]).to eq([1.0, false])
  end
end

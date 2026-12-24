# Session::Container::SharedLane: the voices of a Synth after the first take
# the cells the first one's nodes got.  Whatever it saves, each voice has to
# hold what it would by looking everything up again.
RSpec.describe('MB::Sound::Session::Container::SharedLane') do
  shared = MB::Sound::Session::Container::SharedLane

  # Every knob, and per voice every declared setting's value: a number, or the
  # name of the knob it reads.
  # +over+ is a voice the track plays before it.
  def settings(voice, over: nil)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, buffer_size: 256), realtime: false, buffer_size: 256, raise_errors: true)
    MB::Sound.seed(4)
    MB::Sound::Session.with_context(session: s) do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop
      if over
        MB::Sound.track(:x, clip, &over)
        MB::Sound.bg(:x)
        150.times { s.process_buffer }
      end
      voice.is_a?(Symbol) ? MB::Sound.track(:x, clip, MB::Sound::L.inst.public_send(voice)) : MB::Sound.track(:x, clip, &voice)
      MB::Sound.bg(:x) unless over
    end
    # (those that play or will)
    held = s.send(:held_synths, kept: false)
    synths = s.container(:x).synths.select { |syn| held.key?(syn) }
    lanes = synths.map { |syn|
      syn.lane_graphs.map { |g|
        g.grep(MB::Sound::GraphNode::Declared).map { |n|
          [n.class, n.container_path, n.declared.to_h { |name, _|
            k = n.cell_of(name)
            v = n.declared_value(name)
            [name, k ? [k.name, n.instance_variable_get(:@declared_cells)&.key?(name)] : v.respond_to?(:sample) ? v.class : v]
          }]
        }
      }
    }
    # (an entry's nodes in those voices: a check's build is there until it is
    # collected)
    mine = synths.flat_map(&:lane_graphs).flatten.to_h { |n| [n.__id__, true] }
    entries = s.container(:x).entries.to_h { |path, e| [path, [e.kind, e.knob&.name, e.knob&.latest_value, e.nodes.count { |n| mine[n.__id__] }]] }
    [entries, lanes]
  ensure
    s&.close
    MB::Sound.rewind
  end

  voices = {
    'a plain voice' => ->(c) { MB::Sound.synth(c, voices: 4) { |v| v.hz.saw.lp4(900, resonance: 0.3) * v.amp_env } },
    'numbers that differ by voice' => ->(c) { MB::Sound.synth(c, voices: 4) { |v| v.hz.saw.lp4(800 + 100 * (MB::Sound.next_seed % 7)) * v.amp_env(0.01, 0.1 + 0.01 * (MB::Sound.next_seed % 3), 0.5, 0.1) } },
    'choices that differ by voice' => ->(c) { MB::Sound.synth(c, voices: 4) { |v| v.hz.saw.filter(%i[lp4 hp4 bp4][MB::Sound.next_seed % 3], cutoff: 900) * v.amp_env } },
    'voices of two shapes' => ->(c) { i = -1; MB::Sound.synth(c, voices: 4) { |v| (i += 1).odd? ? v.hz.saw.lp4(900) * v.amp_env : v.hz.square.softclip(0.4, 0.9).lp4(700) * v.amp_env } },
    'channel copies, sums, and cables' => ->(c) { MB::Sound.synth(c, voices: 3) { |v| (v.hz.saw + v.hz.square * 0.3).stereo.lp4(v.env(0.01, 0.2, 0.3, 0.2) * 1500 + 300, drive: MB::Sound.channels(1, 2)) * v.amp_env } },
    'a tempo length, a flanger, and an EQ' => ->(c) { MB::Sound.synth(c, voices: 3) { |v| v.hz.saw.peq({ 300 => 3.db, 900 => -3.db }).lp4(900).flanger * v.amp_env(0.01, 1.n8, 0.4, 0.2) } },
  }
  %i[init jungle_keys dnb_reese].each { |n| voices[n.to_s] = n }

  voices.each do |name, voice|
    it "gives every voice what it would find itself: #{name}" do
      now = settings(voice)
      allow_any_instance_of(shared).to receive(:nodes).and_return(nil)
      allow_any_instance_of(shared).to receive(:cell).and_return(nil)
      expect(settings(voice)).to eq(now)
    end
  end

  # (review of knobs-m5-build-1: a voice like the first was passed over, so the
  # number of the last one that differed stayed in the knob)
  it 'ends with the knob every voice looked up would leave, where they write two numbers or a knob' do
    plain = ->(c) { MB::Sound.synth(c, voices: 3) { |v| v.hz.saw.lp4(700) * v.amp_env } }
    two = ->(c) { i = -1; MB::Sound.synth(c, voices: 3) { |v| v.hz.saw.lp4((i += 1).odd? ? 3000 : 800) * v.amp_env } }
    one = ->(c) { i = -1; MB::Sound.synth(c, voices: 3) { |v| v.hz.saw.lp4((i += 1) == 1 ? MB::Sound.knob(:w, 900.0, range: 20.0..20000.0) : 800) * v.amp_env } }
    now = [two, one].map { |v| settings(v, over: plain) }
    allow_any_instance_of(shared).to receive(:nodes).and_return(nil)
    allow_any_instance_of(shared).to receive(:cell).and_return(nil)
    expect([two, one].map { |v| settings(v, over: plain) }).to eq(now)
  end

  it 'is used by every voice after the first' do
    found = Hash.new(0)
    allow_any_instance_of(shared).to receive(:cell).and_wrap_original { |m, d, path| m.call(d, path).tap { |c| found[path] += 1 if c } }
    later = settings(voices['a plain voice'])[1][0].length - 1
    # (built twice, the check and `bg`)
    expect(later).to be >= 3
    expect(found['lp4/cutoff']).to eq(2 * later)
    expect(found['amp_env/attack']).to eq(2 * later)
  end
end

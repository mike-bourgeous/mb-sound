# What stands on the front of every sound's pages (UI::Inspect::Slots,
# UI::Inspect::Settings; live knobs M5): the panel's knobs and the main
# settings, everything else inside a sound on the pages behind.  slots_spec
# has ten instruments by hand; here the rule on a small sound that is hard
# for it, then on the whole library, and the library's first pages as a
# table, so that a new declaration, or a new class in Settings::MAIN, shows
# what it moves.
#
# After a change meant to move pages: PAGES_UPDATE=1 SLOW=1 rspec this file,
# and read the diff of spec/fixtures/pages/first_pages.txt.
RSpec.describe('the front pages', :aggregate_failures) do
  let(:inspect) { MB::Sound::UI::Inspect }

  FIRST_PAGES = File.expand_path('../../../../fixtures/pages/first_pages.txt', __dir__)

  # The InspectInfo of track :lead playing what the block gives, in a
  # Session of its own that the second block sees too.
  def played(make)
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) do
      make.call
      yield inspect::Gatherer.new.call(s, { track: :lead }), s
    end
  ensure
    s&.close
    MB::Sound.rewind
  end

  def panel?(s, name) = (k = s.knob_named(name)) && MB::Sound::Session::Knobs.panel_knob?(k)

  def filter_env?(i) = i.nodes.any? { |n| n.what == 'filter env' && n.columns.values.any? { |p, c| p == 1 && c > 4 } }

  # What the pages of +i+ (an InspectInfo) break of the rule, as text.
  def problems(i, s)
    detail = i.nodes.flat_map(&:entries).select { |e| e.relevance == inspect::Entries::DETAIL }.to_h { |e| [e.name, true] }
    i.slots.pages.flat_map do |sec, pages|
      pages = pages.drop(1) if sec == :amp && pages.first.title == 'ENV'
      pages.group_by(&:voice).flat_map do |voice, list|
        rows = list.map { |p| p.slots.compact.map(&:name) }
        inner = ->(n) { voice ? !panel?(s, n) && s.knob_named(n) : detail[n] }
        rows.each_with_index.flat_map { |names, n|
          out = []
          names -= list[0].slots.drop(4).compact.map(&:name) if sec == :filter && n.zero? && filter_env?(i) # (columns with a meaning)
          panel = names.select { |x| panel?(s, x) }
          before = rows.first(n).flatten
          out << "#{sec} #{voice} #{n + 1}: #{panel.inspect} behind #{before.reject { |x| panel?(s, x) }.inspect}" if n.positive? && panel.any? && !before.all? { |x| panel?(s, x) }
          out << "#{sec} #{voice} #{n + 1}: detail beside #{names.reject(&inner).inspect}" if names.any?(&inner) && !names.all?(&inner)
          last = names.rindex { |x| panel?(s, x) } || 0
          late = names.first(last).select { |x| (k = s.knob_named(x)) && inspect::Settings.yields?(k) }
          out << "#{sec} #{voice} #{n + 1}: #{late.inspect} before the panel's #{names[last]}" if late.any?
          out
        }
      end
    end
  end

  # (his ambient case: `bow` and `overtone` sat behind the levels of the
  # mixers and the envelopes written before them)
  # (rotary's settings moved to a module of their own and lost their columns)
  it 'has main settings for classes and builders that exist' do
    gone = MB::Sound::UI::Inspect::Settings::MAIN.filter_map { |name, _|
      c = name.split('::').inject(MB::Sound) { |m, n| m&.const_get(n, false) if m&.const_defined?(n, false) }
      next name if c.nil?
      # (a builder's module holds its param lines; a class whose builder has them doesn't)
      name if (!c.respond_to?(:declared) || c.declared.empty?) && MB::Sound::GraphNode.const_defined?("#{name.split('::').last}Settings", false)
    }
    expect(gone).to eq([])
  end

  it "puts an instrument's bow and overtone before the levels, amounts, and envelopes inside it" do
    make = lambda do
      MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) do |c|
        c.synth(voices: 2) { |v|
          bow = MB::Sound.knob(:"lead/bow", 0.4)
          over = MB::Sound.knob(:"lead/overtone", 0.3)
          body = v.hz.saw * 0.5 + v.hz.triangle * 0.3 + (v.freq * 2).tone.sine * 0.2 * v.env(0.01, 0.3, 0.2, 0.1)
          body *= bow
          (body + (v.freq * 3).tone.sine * over * 0.7).lp4(v.env(0.2, 0.4, 0.5, 0.3) * 2000 + 400) * v.amp_env
        }.reverb(mix: 0.2)
      end
    end
    played(make) do |i, s|
      expect(i.error).to be_nil
      expect(s.knobs.keys.grep(/level\z/).length).to be > 3
      expect(problems(i, s)).to eq([])
      expect(i.slots.places(:"lead/bow").map { |sec, page, _| [sec, page] }.uniq.length).to eq(1)
      %i[bow overtone].each { |n| expect(i.slots.places(:"lead/#{n}").first).to match([:source, 0, be <= 2]), "#{n}: #{i.slots.places(:"lead/#{n}").inspect}" }
      # (the reverb's time and amount in front, what is no main setting behind)
      fx = i.slots.section(:fx)
      expect(fx[0].slots.compact.map(&:label)).to eq(%w[decay mix])
      expect(fx[1]).to have_attributes(detail: true)
      expect(fx[1].slots.compact.map(&:label)).to include('shimmer', 'freeze')
    end
  end

  # (acid's resonance, once its code opened it with the note)
  it 'keeps a setting a cable in the code moves where the plain number stands, before the panel, its amount after' do
    pages = [->(_v) { 0.6 }, ->(v) { (v.gate.smooth(2.ms) - 1).around(0.6, 60.db) }].map { |reso|
      make = lambda do
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) do |c|
          c.synth(voices: 1) { |v| v.hz.saw.diode(MB::Sound.knob(:"lead/cutoff", 300.0, range: 40..4000), resonance: reso.(v), drive: MB::Sound.knob(:"lead/drive", 1.5, range: 0..4)) * v.amp_env }
        end
      end
      played(make) { |i, s|
        expect(problems(i, s)).to eq([])
        i.slots.section(:filter)[0].slots.compact.map(&:name)
      }
    }
    expect(pages[0].first(3)).to eq(%i[lead/cutoff lead/diode/resonance lead/drive])
    expect(pages[1].first(3)).to eq(pages[0].first(3))
  end

  it "puts a drum's own settings first and all of its inner numbers on pages behind every drum's" do
    played(-> { MB::Sound.track(:lead, MB::Sound.grid(kick: 'x...', snare: '..x.').loop, MB::Sound::L.kit.tr808) }) do |i, s|
      expect(problems(i, s)).to eq([])
      pages = i.slots.section(:source)
      n = pages.index(&:detail)
      expect(pages.first(n).map(&:voice)).to eq(pages.first(n).map(&:voice).uniq)
      expect(pages.drop(n)).to all(have_attributes(detail: true))
      expect(pages.drop(n).map(&:voice)).to include(:kick, :snare)
    end
  end

  # (the maintainer's glide and sub moved over for them; fixes-1228)
  it 'keeps a knob that takes part in another one\'s setting, and how long a knock rings, after the panel\'s others' do
    played(-> { MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C2, MB::Sound::E2).n4.loop, MB::Sound::L.inst.fretless_bass); MB::Sound.bg(:lead, on: :now) }) do |i, _|
      expect(i.slots.pages[:source].first.slots.first(4).map(&:name)).to eq(%i[lead/glide lead/sub lead/hammer lead/ping[1]/decay])
    end
  end

  # (`delay(0.3)` alone is one node, with no builder around it, whose time is
  # its delay: touching the second one took the first away)
  it 'offers no number whose first touch would take a knob away' do
    code = {
      delay: ->(x) { x.delay(0.3) }, delay2: ->(x) { x.delay(0.3, smooth: 0.1) }, delay3: ->(x) { x.delay(0.3, feedback: 0.4) },
      haas: ->(x) { x.haas(0.01) }, clip: ->(x) { x.clip(-0.5, 0.5) }, quantize: ->(x) { x.quantize(0.1) }, crush: ->(x) { x.crush(bits: 6, rate: 9000) },
      decimate: ->(x) { x.decimate(9000) }, chebyshev: ->(x) { x.chebyshev(1.0, 0.5) }, smooth: ->(x) { x.smooth(0.001) }, peq: ->(x) { x.peq({ 500 => 3.0 }) },
      lp1: ->(x) { x.lp1(900) }, hp1: ->(x) { x.hp1(90) }, lp4: ->(x) { x.lp4(900, resonance: 0.3) }, diode: ->(x) { x.diode(900) }, filter: ->(x) { x.filter(:lowpass, cutoff: 900, quality: 2) },
      formant: ->(x) { x.formant(:a, :e, morph: 0.3) }, width: ->(x) { x.stereo.width(0.5) }, pan: ->(x) { x.pan(0.2) }, tremolo: ->(x) { x.tremolo(5) },
      phaser: ->(x) { x.phaser(0.3) }, freq_shift: ->(x) { x.freq_shift(5) }, softclip: ->(x) { x.softclip(0.4) }, inertia: ->(x) { x.inertia(900) },
    }
    code.each do |word, fx|
      typed = -> { MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| fx.call(c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }) } }
      lines = played(typed) { |i, _| expect(i.error).to be_nil; i.nodes.flat_map(&:entries).filter_map { |e| [e.label, e.line] if e.state == :bind && e.line } }
      lines.each do |label, line|
        played(typed) do |i, s|
          turns = i.slots.index.keys.select { |n| s.knob_named(n) }
          MB::Sound.instance_eval(line)
          i = inspect::Gatherer.new.call(s, { track: :lead })
          expect(turns - i.slots.index.keys).to eq([]), "#{word}'s #{label} (#{line}) took #{turns - i.slots.index.keys} away"
        end
      end
    end
    played(-> { MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }.delay(0.3) } }) do |i, _|
      expect(i.slots.section(:fx)[0].slots.compact.map(&:label).first(3)).to eq(%w[delay wet dry])
      expect(i.nodes.flat_map(&:entries).map(&:label)).not_to include('time')
    end
  end

  it 'offers every number of an effect once, never as one to bind that is a knob already' do
    code = {
      delay: ->(x) { x.delay(0.3, feedback: 0.4, mix: 0.3) }, compress: ->(x) { x.compress(threshold: -20.db, ratio: 4) },
      ping_pong: ->(x) { x.ping_pong(0.3, feedback: 0.4) }, tape_echo: ->(x) { x.tape_echo(time: 0.3, feedback: 0.4) },
      flanger: ->(x) { x.flanger(0.5, depth: 0.7, mix: 0.5) }, softclip: ->(x) { x.softclip(0.4, 0.9) },
      bandpass_series: ->(x) { x.bandpass_series(200, count: 4, ratio: 1.5) },
      # (settings on taps, behind a product, and in a node no section takes)
      multitap: ->(x) { x.multitap(0.1, 0.2) }, squeeze: ->(x) { x.squeeze(depth: 0.5, time: 1.0) }, convolve: ->(x) { x.convolve(MB::Sound.noise.bounce(0.1)) },
      rotary: ->(x) { x.rotary(mix: 0.8) }, chorus: ->(x) { x.chorus(:juno1) }, tremolo: ->(x) { x.tremolo(5, depth: 0.4) },
    }
    code.each do |word, fx|
      played(-> { MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop) { |c| fx.call(c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }) } }) do |i, s|
        es = i.nodes.flat_map(&:entries)
        expect(es.filter_map(&:name).tally.select { |_, n| n > 1 }).to eq({}), word.to_s
        own = s.knobs.keys.map(&:to_s).grep(%r{\Alead/#{word}/}).map { |n| n.split('/').last }
        twice = es.select { |e| e.line && own.include?(e.label.split.last) }
        expect(twice.map(&:name)).to eq([]), word.to_s
        expect(own).not_to be_empty
        # (every number of the effect turns on some page)
        on = i.slots.index.keys
        numbers = s.knobs.select { |n, k| n.to_s.start_with?("lead/#{word}/") && !k.cell.container.entry(k.cell.path).declaration.option? }.keys
        expect(numbers - on).to eq([]), word.to_s
      end
    end
  end

  # One line a page: "acid filter 1: cutoff | diode/resonance | ...".
  def first_pages(name, i)
    i.slots.pages.flat_map do |sec, pages|
      list = pages.reject(&:detail).group_by(&:voice).flat_map { |v, ps| ps.first(sec == :amp && v.nil? ? 2 : 1) }
      list.map { |p| "#{name} #{sec} #{p.title}: #{p.slots.map { |x| x ? x.name.to_s.delete_prefix('lead/') : '-' }.join(' | ')}" }
    end
  end

  it 'has the first pages of the whole library as the table has them, by the rule', :slow, render_budget: { seconds: 90, reason: 'builds every instrument once' } do
    beat = MB::Sound.seq(*(35..81).to_a).n16.loop
    clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
    list = MB::Sound::Library.index.entries(kind: :instrument).reject { |e| "#{e.head_path} #{e.location}".match?(/sq80/i) }
    list += %i[tr808 tr909].map { |k| MB::Sound::L.kit.public_send(k) }
    got = {}
    broken = []
    list.each do |e|
      [clip, beat].each do |c|
        played(-> { MB::Sound.track(:lead, e); MB::Sound.bg(:lead, c) }) do |i, s|
          2.times { s.process_buffer }
          i = inspect::Gatherer.new.call(s, { track: :lead })
          broken << "#{e.name}: #{i.error}" if i.error
          broken.concat(problems(i, s).map { |t| "#{e.name} #{t}" })
          got[e.name.to_s] = first_pages(e.name, i)
        end
        break
      rescue MB::Sound::Arrangement::PatchCheck::PatchError, MB::Sound::GraphIO::LoadError # (a kit takes drum notes)
        raise if c.equal?(beat)
      end
    end
    expect(broken).to eq([])
    if ENV['PAGES_UPDATE'] == '1'
      FileUtils.mkdir_p(File.dirname(FIRST_PAGES))
      File.write(FIRST_PAGES, "#{got.sort.flat_map(&:last).join("\n")}\n")
    end
    # (an instrument new to the library is held to the rule alone until the
    # table is written again)
    want = File.readlines(FIRST_PAGES, chomp: true).group_by { |l| l[/\A\S+/] }
    expect(want.keys - got.keys).to eq([])
    expect(got.slice(*want.keys).values.flatten).to match_array(want.values.flatten)
  end
end
